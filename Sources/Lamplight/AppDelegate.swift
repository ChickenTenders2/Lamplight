import AppKit
import SceneKit
import SwiftUI

enum Mode: String { case wallpaper, window }

final class StageWindow: NSWindow {
    var wallpaper = true
    override var canBecomeKey: Bool { !wallpaper }
    override var canBecomeMain: Bool { !wallpaper }
}

/// Draws below native on Retina screens: 80% is a third less graphics work with no visible change at that pixel density.
/// SCNView always renders at its own full backing size, so it is laid out smaller and scaled back up.
final class StageHost: NSView {
    private let stage: SCNView
    var retinaScale: CGFloat = 0.8 { didSet { needsLayout = true } }
    init(_ stage: SCNView, frame: NSRect) {
        self.stage = stage
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
        addSubview(stage)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let k: CGFloat = (window?.backingScaleFactor ?? 1) > 1 ? retinaScale : 1
        // From the corner, because AppKit layers scale their children about the origin.
        stage.frame = CGRect(x: 0, y: 0, width: bounds.width * k, height: bounds.height * k)
        layer?.sublayerTransform = CATransform3DMakeScale(1 / k, 1 / k, 1)
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let spotify = Spotify()
    private let stage = TurntableScene()
    private let lyrics = Lyrics()
    private var recent: RecentAlbums?
    private let controls = ControlsModel()
    private let status: NSStatusItem = {
        // New icons land at the far left, where the notch or a menu bar tidier can swallow them.
        // Ask for a spot near the clock the first time; after that macOS remembers wherever you drag it.
        let name = "main", key = "NSStatusItem Preferred Position " + name
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(200, forKey: key) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = name
        return item
    }()
    private var window: StageWindow?
    private var sentinel: NSWindow?
    private var view: SCNView?
    private var host: StageHost?
    private var mouseMonitor: Any?
    private var hideTimer: Timer?
    private var artTask: URLSessionDataTask?
    private var albumKey = ""
    private var idle = false
    private var wokeAt = Date()
    private var placedOn: (name: String, frame: NSRect)?

    private var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .wallpaper }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "mode") }
    }
    /// Only ever changed from the menu.
    private var batterySaver: Bool {
        get { UserDefaults.standard.bool(forKey: "batterySaver") }
        set { UserDefaults.standard.set(newValue, forKey: "batterySaver") }
    }
    private var plainWall: Bool {
        get { UserDefaults.standard.bool(forKey: "plainWall") }
        set { UserDefaults.standard.set(newValue, forKey: "plainWall") }
    }
    /// The chosen monitor, else the first one that isn't the main display.
    private var screen: NSScreen? {
        let saved = UserDefaults.standard.string(forKey: "display")
        return NSScreen.screens.first { $0.localizedName == saved } ?? NSScreen.screens.dropFirst().first ?? NSScreen.screens.first
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        status.button?.image = NSImage(systemSymbolName: "lamp.table.fill", accessibilityDescription: "Lamplight")
        let menu = NSMenu(); menu.delegate = self
        status.menu = menu
        controls.spotify = spotify
        stage.onSettled = { [weak self] in DispatchQueue.main.async { self?.rest() } }
        stage.showsLeaves = !plainWall
        lyrics.enabled = !UserDefaults.standard.bool(forKey: "hideLyrics")
        lyrics.onChange = { [weak self] in self?.stage.setWall($0) }
        spotify.onChange = { [weak self] in self?.show($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Demo runs keep their hands off your real history unless given a file with --recent.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--recent"), i + 1 < args.count { recent = RecentAlbums(file: URL(fileURLWithPath: args[i + 1])) }
        else if !args.contains("--demo") { recent = RecentAlbums() }
        if let recent {
            stage.restore(recent.load())
            stage.onAlbumsChanged = { recent.save($0) }
        }
        stage.setCaption("Lamplight", "Waiting for Spotify", animated: false)
        openWindow()
        spotify.start()
    }

    /// Opening the app again while it's running shows its menu, so it's reachable even if the icon is hidden.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        DispatchQueue.main.async { self.status.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
        return false
    }

    func applicationWillTerminate(_ n: Notification) { recent?.finish() }

    // MARK: Spotify -> scene

    private func show(_ p: Playback) {
        let old = controls.playback
        controls.playback = p
        stage.update(p)
        let moved = abs(p.position - old.livePosition) > 1.5
        if p.status != old.status || p.track != old.track || moved { wake() }

        lyrics.update(p)
        guard let t = p.track else {
            switch p.status {
            case .needsPermission: stage.setCaption("Permission needed", "System Settings › Privacy & Security › Automation › Lamplight")
            case .notRunning: stage.setCaption("Lamplight", "Open Spotify to begin")
            default: stage.setCaption("Lamplight", "Play something")
            }
            return
        }
        stage.setCaption(t.name, t.artist.isEmpty ? t.album : t.artist)
        let key = t.artURL?.absoluteString ?? "none:" + t.album
        guard key != albumKey else { return }
        albumKey = key
        artTask?.cancel()
        let fallback = { self.stage.setRecord(key: "plain:" + key, art: Tex.cover(abs(key.hashValue))); self.wake() }
        guard let url = t.artURL else { return fallback() }
        artTask = URLSession.shared.dataTask(with: url) { data, _, error in
            if (error as? URLError)?.code == .cancelled { return }
            let img = data.flatMap { NSBitmapImageRep(data: $0)?.cgImage }.map(Tex.decoded)
            DispatchQueue.main.async {
                guard self.albumKey == key else { return }
                if let img { self.stage.setRecord(key: key, art: img); self.wake() }
                else { fallback(); self.albumKey = "" }   // retry on the next refresh
            }
        }
        artTask?.resume()
    }

    // MARK: Window

    private func openWindow() {
        guard let screen else { return }
        placedOn = (screen.localizedName, screen.frame)
        view?.delegate = nil
        window?.delegate = nil
        window?.orderOut(nil)
        sentinel?.delegate = nil
        sentinel?.orderOut(nil)
        sentinel = nil

        let wallpaper = mode == .wallpaper
        NSApp.setActivationPolicy(wallpaper ? .accessory : .regular)
        let frame = wallpaper ? screen.frame : screen.visibleFrame.insetBy(dx: 80, dy: 60)
        let w = StageWindow(contentRect: frame,
                            styleMask: wallpaper ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        w.wallpaper = wallpaper
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.title = "Lamplight"
        w.delegate = self

        let v = SCNView(frame: NSRect(origin: .zero, size: frame.size))
        v.scene = stage.scene
        v.pointOfView = stage.camera
        v.delegate = stage
        v.antialiasingMode = .multisampling4X
        let content = NSView(frame: v.frame)
        let h = StageHost(v, frame: v.frame)
        content.addSubview(h)
        host = h

        if wallpaper {
            // Above the system wallpaper, below desktop icons.
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            w.ignoresMouseEvents = true
            w.hasShadow = false
        } else {
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.collectionBehavior = [.fullScreenPrimary]
            let bar = NSHostingView(rootView: ControlsView(model: controls))
            bar.sizingOptions = []
            bar.frame = content.bounds; bar.autoresizingMask = [.width, .height]
            content.addSubview(bar)
        }
        w.contentView = content
        w.setFrame(frame, display: true)
        view = v
        applyQuality()
        window = w
        setMouseTracking(!wallpaper)
        if wallpaper { w.orderFront(nil); watchMiddle(of: screen, above: w) } else {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if self.window === w { w.toggleFullScreen(nil) } }
        }
        wake()
    }

    func windowWillClose(_ n: Notification) {
        guard mode == .window else { return }
        mode = .wallpaper
        DispatchQueue.main.async { self.openWindow() }
    }

    /// A maximised window leaves the menu bar strip, and often the Dock, uncovered, so macOS still calls the wallpaper visible.
    /// This empty window sits over the rest of it; once macOS says it is hidden, only edges are left showing.
    private func watchMiddle(of screen: NSScreen, above w: NSWindow) {
        let s = NSWindow(contentRect: middle(of: screen), styleMask: [.borderless], backing: .buffered, defer: false)
        s.isReleasedWhenClosed = false
        s.isOpaque = false
        s.backgroundColor = .clear
        s.hasShadow = false
        s.ignoresMouseEvents = true
        s.level = w.level
        s.collectionBehavior = w.collectionBehavior
        s.delegate = self
        s.setFrame(middle(of: screen), display: true)
        s.order(.above, relativeTo: w.windowNumber)
        sentinel = s
    }
    /// Inset past rounded window corners and the gaps left by tiled windows.
    private func middle(of screen: NSScreen) -> NSRect { screen.visibleFrame.insetBy(dx: 40, dy: 40) }

    /// Stop drawing entirely while something covers the scene.
    func windowDidChangeOcclusionState(_ n: Notification) { applyRendering() }
    /// Also fires for menu bar and Dock changes, including our own full screen, so only react to a real move.
    @objc private func screensChanged() {
        if let screen, screen.localizedName != placedOn?.name || screen.frame != placedOn?.frame { openWindow() }
        else if let screen { sentinel?.setFrame(middle(of: screen), display: false) }
    }

    /// SceneKit picks an even split of the refresh rate, so 60 would become 100 on a 100 Hz display.
    private func applyQuality() {
        view?.preferredFramesPerSecond = batterySaver ? 30 : 50
        host?.retinaScale = batterySaver ? 0.6 : 0.8
    }

    private func wake() { idle = false; wokeAt = Date(); applyRendering() }
    /// Waits a moment after the last change so caption and light fades can finish.
    private func rest() { if !idle, controls.playback.status != .playing, Date().timeIntervalSince(wokeAt) > 5 { idle = true; applyRendering() } }
    private func applyRendering() {
        let on = !idle && ((sentinel ?? window)?.occlusionState.contains(.visible) ?? false)
        view?.isPlaying = on
        spotify.closeWatch = on
    }

    private func setMouseTracking(_ on: Bool) {
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        controls.visible = false
        guard on else { return }
        window?.acceptsMouseMovedEvents = true
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .keyDown]) { [weak self] e in
            guard let self, e.window === self.window else { return e }
            if e.type == .keyDown {
                switch e.keyCode {
                case 49: self.spotify.playPause(); return nil        // space
                case 124: self.spotify.next(); return nil            // right arrow
                case 123: self.spotify.previous(); return nil        // left arrow
                default: return e
                }
            }
            self.controls.visible = true
            self.hideTimer?.invalidate()
            self.hideTimer = .scheduledTimer(withTimeInterval: 2.5, repeats: false) { _ in self.controls.visible = false }
            return e
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ t: String, _ a: Selector?, on: Bool = false, _ obj: Any? = nil, to m: NSMenu? = nil) {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off; i.representedObject = obj
            (m ?? menu).addItem(i)
        }
        let p = controls.playback
        if let t = p.track {
            item(t.artist.isEmpty ? t.name : "\(t.name) – \(t.artist)", nil)
            item(p.status == .playing ? "Pause" : "Play", #selector(playPause))
            item("Next", #selector(next))
            item("Previous", #selector(previous))
        } else if p.status == .needsPermission {
            item("Allow Spotify Access…", #selector(openPrivacy))
        } else {
            item(p.status == .notRunning ? "Spotify isn’t open" : "Nothing playing", nil)
        }
        menu.addItem(.separator())
        item("Wallpaper", #selector(setMode), on: mode == .wallpaper, Mode.wallpaper.rawValue)
        item("Full Screen with Controls", #selector(setMode), on: mode == .window, Mode.window.rawValue)
        menu.addItem(.separator())
        let none = p.track != nil && lyrics.enabled && !lyrics.available
        item(none ? (lyrics.searching ? "Show Lyrics (looking…)" : "Show Lyrics (none for this song)") : "Show Lyrics",
             #selector(toggleLyrics), on: lyrics.enabled)
        item("Battery Saver", #selector(toggleSaver), on: batterySaver)
        let walls = NSMenu()
        item("Leaf Shadows", #selector(setBackground), on: !plainWall, false, to: walls)
        item("Plain", #selector(setBackground), on: plainWall, true, to: walls)
        let b = NSMenuItem(title: "Background", action: nil, keyEquivalent: ""); b.submenu = walls
        menu.addItem(b)
        let displays = NSMenu()
        for s in NSScreen.screens { item(s.localizedName, #selector(setDisplay), on: s == screen, s.localizedName, to: displays) }
        let d = NSMenuItem(title: "Display", action: nil, keyEquivalent: ""); d.submenu = displays
        menu.addItem(d)
        menu.addItem(.separator())
        item("Quit Lamplight", #selector(quit))
    }

    @objc private func playPause() { spotify.playPause() }
    @objc private func next() { spotify.next() }
    @objc private func previous() { spotify.previous() }
    @objc private func toggleSaver() { batterySaver.toggle(); applyQuality() }
    @objc private func toggleLyrics() {
        UserDefaults.standard.set(lyrics.enabled, forKey: "hideLyrics")
        lyrics.enabled.toggle()
        wake()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }
    @objc private func setMode(_ i: NSMenuItem) {
        guard let m = (i.representedObject as? String).flatMap(Mode.init), m != mode else { return }
        mode = m; openWindow()
    }
    @objc private func setBackground(_ i: NSMenuItem) {
        plainWall = i.representedObject as? Bool ?? false
        stage.showsLeaves = !plainWall
        wake()
    }
    @objc private func setDisplay(_ i: NSMenuItem) {
        UserDefaults.standard.set(i.representedObject as? String, forKey: "display"); openWindow()
    }

    /// `--selfie name`: save what the live window draws at a few moments, print its state, then quit.
    func scheduleSelfies(_ path: String) {
        let args = CommandLine.arguments
        let times = args.firstIndex(of: "--at").map { args[$0 + 1].split(separator: ",").compactMap { Double($0) } } ?? [3.0, 5.3, 9.0]
        for t in times {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [self] in
                guard let view, let window else { return }
                if t == times.first { controls.visible = true }
                if let tiff = view.snapshot().tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(path)-\(t).png"))
                }
                defer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.stage.longestGap = 0 } }   // skip the stall from saving
                // SceneKit snapshots leave out the SwiftUI bar, so save it on its own.
                if t == times.last, mode == .window, let bar = window.contentView?.subviews.last,
                   let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) {
                    bar.cacheDisplay(in: bar.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(path)-controls.png"))
                }
                let p = controls.playback
                print("t=\(t) status=\(p.status) track=\(p.track?.album ?? "-") timedLyrics=\(lyrics.available) pos=\(p.livePosition) screen=\(window.screen?.localizedName ?? "?") frame=\(window.frame) fullscreen=\(window.styleMask.contains(.fullScreen)) visible=\(window.occlusionState.contains(.visible)) drawing=\(view.isPlaying) pixels=\((view.layer as? CAMetalLayer)?.drawableSize ?? .zero) shownAt=\(view.superview?.layer?.convert(view.layer?.bounds ?? .zero, from: view.layer) ?? .zero) icon=\(status.button?.window?.frame ?? .zero) iconVisible=\(status.button?.window?.occlusionState.contains(.visible) ?? false) frames=\(stage.frameCount) longestGap=\(Int(stage.longestGap * 1000))ms mode=\(mode)")
                fflush(stdout)
                if t == times.last { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) } }
            }
        }
    }
}
