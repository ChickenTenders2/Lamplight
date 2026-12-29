import AppKit

/// An album cover on the desk. An empty key marks a stand-in rather than something you played.
final class Record {
    let key: String, image: CGImage
    /// Encoded once and reused, so covers don't lose quality each time the pile is saved.
    lazy var data: Data? = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.92])

    init(key: String, image: CGImage) { self.key = key; self.image = image }
    fileprivate init?(_ s: RecentAlbums.Saved) {
        guard !s.key.isEmpty, let i = NSBitmapImageRep(data: s.image)?.cgImage else { return nil }
        key = s.key; image = Tex.decoded(i)
        data = s.image
    }
}

/// Keeps the current album and the pile on disk, newest first.
final class RecentAlbums {
    fileprivate struct Saved: Codable { var key: String; var image: Data }
    private let file: URL
    private let queue = DispatchQueue(label: "recent-albums", qos: .utility)

    init(file: URL = .applicationSupportDirectory.appending(path: "Lamplight/recent-albums.plist")) { self.file = file }

    func load() -> [Record] {
        guard let d = try? Data(contentsOf: file), let s = try? PropertyListDecoder().decode([Saved].self, from: d) else { return [] }
        return s.compactMap(Record.init)
    }

    func save(_ records: [Record]) {
        queue.async { [file] in
            let saved = records.compactMap { r in r.data.map { Saved(key: r.key, image: $0) } }
            let enc = PropertyListEncoder(); enc.outputFormat = .binary
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try enc.encode(saved).write(to: file, options: .atomic)
            } catch { NSLog("Couldn't save recent albums: %@", "\(error)") }
        }
    }

    /// Waits for any save still in progress.
    func finish() { queue.sync {} }
}
