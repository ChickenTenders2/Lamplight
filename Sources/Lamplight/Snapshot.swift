import SceneKit

/// `Lamplight --snapshot out.png [--size 1920x1080] [--art cover.jpg] [--title T] [--artist A] [--progress 0.4] [--lyric L --next N] [--seconds 10] [--plain]`
/// Renders one still without opening a window; handy when tuning the look.
func renderSnapshot(_ args: [String]) {
    func opt(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    guard let out = opt("--snapshot") else { return }
    let size = (opt("--size") ?? "1920x1080").split(separator: "x").compactMap { Double($0) }
    let s = TurntableScene()
    let progress = Double(opt("--progress") ?? "") ?? 0.4
    let track = Track(id: "demo", name: opt("--title") ?? "After the Rain", artist: opt("--artist") ?? "The Night Shift",
                      album: "Demo", duration: 200, artURL: nil)
    if let p = opt("--art"), let i = NSImage(contentsOfFile: p)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        s.setRecord(key: "demo", art: i, animated: false)
    }
    s.setCaption(track.name, track.artist, animated: false)
    if let l = opt("--lyric") { s.setWall(.lyric(l, next: opt("--next") ?? ""), animated: false) }
    s.update(Playback(status: args.contains("--paused") ? .paused : .playing, track: track, position: progress * 200))
    s.showsLeaves = !args.contains("--plain")
    for _ in 0..<Int((Double(opt("--seconds") ?? "") ?? 10) * 60) { s.step(1 / 60) }
    let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    r.scene = s.scene; r.pointOfView = s.camera
    let img = r.snapshot(atTime: 0, with: CGSize(width: size[0], height: size[1]), antialiasingMode: .multisampling4X)
    guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")
}
