import Foundation

struct LyricLine: Equatable { var time: Double; var text: String }

/// What the wall shows: the song title, or the line being sung and the one after it.
enum Wall: Equatable { case title; case lyric(String, next: String) }

/// Fetches timed lyrics from lrclib.net and works out which line belongs on the wall.
final class Lyrics {
    var onChange: ((Wall) -> Void)?
    var enabled = true { didSet { if enabled != oldValue { trackID = nil; lines = []; update(playback) } } }
    private(set) var searching = false
    var available: Bool { !lines.isEmpty }

    private var playback = Playback()
    private var trackID: String?, lines: [LyricLine] = [], index: Int?
    private var cache: [String: [LyricLine]] = [:]
    private var timer: Timer?, retryAt = Date.distantPast

    static let lead = 0.25          // start each fade early so the line is readable when it's sung
    static let longBreak = 8.0      // gaps longer than this bring the title back

    func update(_ p: Playback) {
        playback = p
        if p.track?.id != trackID {
            trackID = p.track?.id; lines = []; index = nil; retryAt = .distantPast; searching = false
        }
        if enabled, lines.isEmpty, !searching, let t = p.track, Date() > retryAt { load(t) }
        tick()
    }

    private func tick() {
        timer?.invalidate()
        guard enabled, !lines.isEmpty, playback.track != nil else { onChange?(.title); return }
        let pos = playback.livePosition + Self.lead
        var i = lines.lastIndex { $0.time <= pos }
        // Position reads wobble slightly; don't let one flip back to the line just left.
        if let last = index, i == last - 1 || (i == nil && last == 0), lines[last].time - pos < 0.6 { i = last }
        index = i
        onChange?(Self.wall(lines, at: i, pos: pos))

        guard playback.status == .playing else { return }
        var due = [Double]()
        if let n = lines[((i ?? -1) + 1)...].first { due.append(n.time - pos) }
        if let i { due.append(lines[i].time + Self.longBreak - pos) }
        guard let wait = due.filter({ $0 > 0 }).min() else { return }
        let t = Timer(timeInterval: wait + 0.01, repeats: false) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    static func wall(_ lines: [LyricLine], at i: Int?, pos: Double) -> Wall {
        guard let i else { return .title }
        let next = i + 1 < lines.count ? lines[i + 1] : nil
        if lines[i].text.isEmpty {
            // Instrumental: hint at the next line if it's close, otherwise show the title.
            guard let n = lines[i...].first(where: { !$0.text.isEmpty }), n.time - lines[i].time < longBreak else { return .title }
            return .lyric("", next: n.text)
        }
        // A sung line can be long, so only leave it once the following one is far off too.
        if pos - lines[i].time >= longBreak, (next?.time ?? .infinity) - pos > 3 { return .title }
        return .lyric(lines[i].text, next: next?.text ?? "")
    }

    /// Parses "[mm:ss.xx] text"; one line may carry several stamps.
    static func parse(_ lrc: String) -> [LyricLine] {
        let stamp = #/\[(\d+):(\d+(?:\.\d+)?)\]/#
        return lrc.split(whereSeparator: \.isNewline).flatMap { raw -> [LyricLine] in
            let text = raw.replacing(stamp, with: "").trimmingCharacters(in: .whitespaces)
            let clean = text.contains { $0.isLetter || $0.isNumber } ? text : ""    // "♪" counts as a break
            return raw.matches(of: stamp).map { LyricLine(time: Double($0.1)! * 60 + Double($0.2)!, text: clean) }
        }.sorted { $0.time < $1.time }
    }

    // MARK: Loading

    private struct Hit: Decodable { var duration: Double?; var syncedLyrics: String? }

    private func load(_ t: Track) {
        if CommandLine.arguments.contains("--demo") { lines = Self.demo; return }
        // Songs only: never send the names of podcasts, ads or your own local files.
        guard t.id.hasPrefix("spotify:track:"), !t.artist.isEmpty else { return }
        if let c = cache[t.id] { lines = c; if c.isEmpty { retryAt = .distantFuture }; return }
        searching = true
        Task { @MainActor in
            let found = await Self.find(t)
            if let found { cache[t.id] = found }
            guard trackID == t.id else { return }
            searching = false
            lines = found ?? []
            retryAt = found == nil ? Date().addingTimeInterval(30) : .distantFuture
            tick()
        }
    }

    /// Timed lines, empty if the song has none, nil if the service couldn't be reached.
    private static func find(_ t: Track) async -> [LyricLine]? {
        func ask<T: Decodable>(_ path: String, _ q: [String: String], _: T.Type) async throws -> T? {
            var c = URLComponents(string: "https://lrclib.net/api/" + path)!
            c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            var r = URLRequest(url: c.url!, timeoutInterval: 15)
            r.setValue("Lamplight/0.2", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return nil }
            guard code == 200 else { throw URLError(.badServerResponse) }
            return try JSONDecoder().decode(T.self, from: data)
        }
        do {
            let exact = try await ask("get", ["track_name": t.name, "artist_name": t.artist, "album_name": t.album,
                                              "duration": String(Int(t.duration.rounded()))], Hit.self)
            // Some uploads put plain text in the timed field, so trust only what actually parses.
            let lines = parse(exact?.syncedLyrics ?? "")
            if !lines.isEmpty { return lines }
            // Drop "(feat. …)" and " - 2011 Remaster", then take the timed version closest in length.
            let name = t.name.replacing(#/\s*[\(\[](feat|ft|with)\b[^\)\]]*[\)\]]/#.ignoresCase(), with: "")
                .replacing(#/\s+-\s+.*(remaster|version|edit|mono|stereo).*$/#.ignoresCase(), with: "")
            let hits = try await ask("search", ["track_name": name, "artist_name": t.artist], [Hit].self) ?? []
            func off(_ h: Hit) -> Double { abs((h.duration ?? 0) - t.duration) }
            return hits.filter { off($0) <= 3 }.sorted { off($0) < off($1) }
                .lazy.map { parse($0.syncedLyrics ?? "") }.first { !$0.isEmpty } ?? []
        } catch { return nil }
    }

    private static let demo: [LyricLine] = parse("""
    [00:01.50]Needle down and the room turns gold
    [00:04.50]Every little crackle is a story being told, and we keep on listening
    [00:07.50]Side by side
    [00:58.00]Needle down and the room turns gold
    [01:01.00]Every little crackle is a story being told, and we keep on listening
    [01:04.00]Side by side
    """)
}
