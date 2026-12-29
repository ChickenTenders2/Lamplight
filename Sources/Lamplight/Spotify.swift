import AppKit

struct Track: Equatable {
    var id: String
    var name: String
    var artist: String
    var album: String
    var duration: Double   // seconds
    var artURL: URL?
}

struct Playback {
    enum Status: Equatable { case notRunning, needsPermission, stopped, paused, playing }
    var status: Status = .notRunning
    var track: Track?
    var position: Double = 0
    var readAt = Date()

    /// Position right now, extrapolated from the last read.
    var livePosition: Double {
        let p = status == .playing ? position + Date().timeIntervalSince(readAt) : position
        return min(max(p, 0), track?.duration ?? 0)
    }
}

/// Talks to the local Spotify app over Apple events. No login or web API.
final class Spotify {
    static let bundleID = "com.spotify.client"
    var onChange: ((Playback) -> Void)?
    private(set) var playback = Playback()
    private var timer: Timer?
    private var permitted = false
    private var asking = false

    private lazy var readScript = NSAppleScript(source: """
    with timeout of 2 seconds
      tell application id "\(Spotify.bundleID)"
        set s to player state as text
        if s is "stopped" then return {s}
        set t to current track
        set art to ""
        try
          set art to artwork url of t
        end try
        return {s, player position, id of t, name of t, artist of t, album of t, duration of t, art}
      end tell
    end timeout
    """)

    private var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    /// `--demo`: a pretend player that starts one album, then switches to another after 4 seconds.
    private func startDemo() {
        func play(_ album: String, _ at: Double) {
            publish(Playback(status: .playing, track: Track(id: album, name: album, artist: "Demo Artist", album: album, duration: 200, artURL: nil), position: at))
        }
        play("First Album", 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { play("Second Album", 0) }
    }

    func start() {
        if CommandLine.arguments.contains("--demo") { return startDemo() }
        // Spotify posts this whenever the track or play state changes; the timer catches seeks.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(changed),
            name: .init("com.spotify.client.PlaybackStateChanged"), object: nil,
            suspensionBehavior: .deliverImmediately)
        schedule()
        refresh()
    }

    /// Check often only while the scene is moving on screen; notifications cover the rest.
    var closeWatch = true {
        didSet {
            guard closeWatch != oldValue, timer != nil else { return }
            schedule()
            if closeWatch { DispatchQueue.main.async { self.refresh() } }
        }
    }
    private func schedule() {
        timer?.invalidate()
        let every = closeWatch ? 3.0 : 12.0
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = every / 4   // lets macOS batch wakeups
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func changed() { DispatchQueue.main.async { self.refresh() } }

    func refresh() {
        guard isRunning else { return publish(Playback(status: .notRunning)) }   // never launch Spotify
        guard permitted else { return askPermission() }
        var err: NSDictionary?
        guard let r = readScript?.executeAndReturnError(&err), err == nil else {
            if (err?[NSAppleScript.errorNumber] as? Int) == -1743 { permitted = false }
            return   // transient failure: keep the last state, the timer retries
        }
        guard r.numberOfItems >= 8 else { return publish(Playback(status: .stopped)) }
        func s(_ i: Int) -> String { r.atIndex(i)?.stringValue ?? "" }
        let art = URL(string: s(8)).flatMap { $0.scheme == "https" ? $0 : nil }
        let track = Track(id: s(3), name: s(4), artist: s(5), album: s(6),
                          duration: (r.atIndex(7)?.doubleValue ?? 0) / 1000, artURL: art)
        publish(Playback(status: s(1) == "playing" ? .playing : .paused, track: track,
                         position: r.atIndex(2)?.doubleValue ?? 0))
    }

    /// The system prompt blocks its caller, so ask off the main thread.
    private func askPermission() {
        guard !asking else { return }
        asking = true
        DispatchQueue.global().async {
            let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
            let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
            DispatchQueue.main.async {
                self.asking = false
                self.permitted = status == noErr
                if self.permitted { self.refresh() }
                else if status == OSStatus(errAEEventNotPermitted) { self.publish(Playback(status: .needsPermission)) }
            }
        }
    }

    private func publish(_ p: Playback) { playback = p; onChange?(p) }

    func playPause() { send("playpause") }
    func next() { send("next track") }
    func previous() { send("previous track") }
    func seek(to seconds: Double) { send("set player position to \(Int(seconds))") }

    private func send(_ command: String) {
        guard isRunning, permitted else { return }
        var err: NSDictionary?
        NSAppleScript(source: "with timeout of 2 seconds\ntell application id \"\(Self.bundleID)\" to \(command)\nend timeout")?
            .executeAndReturnError(&err)
        if let err { NSLog("Spotify command failed: %@", err) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.refresh() }
    }
}
