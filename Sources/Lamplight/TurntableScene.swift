import SceneKit

/// The desk, the turntable and all of its motion. 1 unit = 10 cm.
final class TurntableScene: NSObject, SCNSceneRendererDelegate {
    let scene = SCNScene()
    let camera = SCNNode()
    /// Called on the render thread when motion has fully settled, so the view can stop drawing.
    var onSettled: (() -> Void)?

    // Layout
    private let deckTop: Float = 0.62
    private let discCenter = SIMD3<Float>(-0.38, 0, 0.08)     // relative to the deck
    private let pivot = SIMD3<Float>(1.72, 0, -1.02)
    private let armLength: Float = 2.5

    // Nodes
    private let deck = SCNNode(), platter = SCNNode(), disc = SCNNode()
    private let armYaw = SCNNode(), armPitch = SCNNode()
    private let sleeve = SCNNode(), glow = SCNNode()
    private let names = SCNNode(), caption = SCNNode(), credit = SCNNode()
    private let leaves = SCNNode(), leftLeaves = SCNNode(), rightLeaves = SCNNode()
    private let verses = (0..<2).map { _ in (node: SCNNode(), rest: SIMD3<Float>(0, 3.1, -2.97)) }
    private let sleeveSkin = CoverSkin(Tex.cover(0), roughness: 0.42, glow: 0.16)   // glow keeps dark covers readable in a dim room
    private let labelSkin = CoverSkin(Tex.cover(0), roughness: 0.55, glow: 0.12)
    private let stackSkins = (1...3).map { CoverSkin(Tex.cover($0), roughness: 0.45) }

    // Motion, shared between the main and render threads
    private struct Motion {
        var playing = false, hasTrack = false
        var blend: Float?, hurry = false      // progress of an album change; hurry when another is waiting
        var position = 0.0, duration = 1.0, readAt = Date()
    }
    private var motion = Motion()
    private let lock = NSLock()
    private var omega: Float = 0, angle: Float = 0, pitch: Float = 0, yaw: Float = 0
    private var breeze: Float = 0   // seconds of sway so far
    private var pitchSpeed: Float = 0, yawSpeed: Float = 0
    private var glowFrom = SIMD3<Float>(1, 0.5, 0), glowTo = SIMD3<Float>(1, 0.5, 0)   // set before a blend starts, read during it
    private var lastTime: TimeInterval?
    private(set) var frameCount = 0
    var longestGap = 0.0

    // Main thread only
    private var current: Record?, wanted: Record?
    private var pile = (1...3).map { Record(key: "", image: Tex.cover($0)) }   // top first
    /// Told about every album change: the record now playing, then the pile.
    var onAlbumsChanged: (([Record]) -> Void)?
    private var blending = false, captionText = ""
    private var wall = Wall.title, verse = 0   // `verse` is the next plane to write on

    override init() {
        super.init()
        buildRoom(); buildDeck(); buildArm(); buildSleeve(); buildLamp(); buildStack(); buildLights(); buildCamera()
        yaw = armYawFor(radius: 1.88)
        glowTo = Self.rgb(Tex.accent(Tex.cover(0)))
        glow.light?.color = Tex.accent(Tex.cover(0))
    }

    // MARK: Input (main thread)

    var showsLeaves: Bool {
        get { !leaves.isHidden }
        set { leaves.isHidden = !newValue }
    }

    func update(_ p: Playback) {
        lock.lock()
        motion.playing = p.status == .playing
        motion.hasTrack = p.track != nil
        motion.position = p.position
        motion.duration = max(p.track?.duration ?? 1, 1)
        motion.readAt = p.readAt
        lock.unlock()
    }

    func setCaption(_ title: String, _ sub: String, animated: Bool = true) {
        guard captionText != title + "\n" + sub else { return }
        captionText = title + "\n" + sub
        let big = Tex.caption(title, sub), small = Tex.credit(title, sub)
        let swap = { [caption, credit] in
            caption.geometry?.firstMaterial?.diffuse.contents = big
            credit.geometry?.firstMaterial?.diffuse.contents = small
        }
        guard animated else { return swap() }
        // Fades the parent, so setWall can move between title and credit independently.
        names.removeAllActions()
        let out = SCNAction.fadeOut(duration: 0.4), back = SCNAction.fadeIn(duration: 0.8)
        out.timingMode = .easeInEaseOut; back.timingMode = .easeInEaseOut
        names.runAction(.sequence([out, .run { _ in swap() }, back]))
    }

    /// Switches the wall between the title and lyrics, rolling each new line up from below.
    func setWall(_ w: Wall, animated: Bool = true) {
        guard w != wall else { return }
        wall = w
        let rest = verses[0].rest, out = verses[1 - verse].node, on = verses[verse].node
        func fade(_ n: SCNNode, to o: CGFloat, _ d: Double) {
            n.removeAllActions()
            if animated { n.runAction(.fadeOpacity(to: o, duration: d)) } else { n.opacity = o }
        }
        let title = w == .title
        fade(caption, to: title ? 1 : 0, 0.5)
        fade(credit, to: title ? 0 : 0.75, 0.8)
        out.removeAllActions()
        if animated { out.runAction(.group([.fadeOut(duration: 0.28), .move(to: SCNVector3(rest + [0, 0.16, 0]), duration: 0.35)])) } else { out.opacity = 0 }
        guard case let .lyric(now, next) = w else { return }
        on.removeAllActions()
        on.geometry?.firstMaterial?.diffuse.contents = Tex.verse(now, next)
        on.opacity = 0
        on.simdPosition = rest - [0, 0.16, 0]
        let rise = SCNAction.group([.fadeIn(duration: 0.4), .move(to: SCNVector3(rest), duration: 0.45)])
        rise.timingMode = .easeOut
        if animated { on.runAction(rise) } else { on.opacity = 1; on.simdPosition = rest }
        verse = 1 - verse
    }

    /// Puts a new record on. `key` identifies the album, so songs from the same one don't trigger a change.
    func setRecord(key: String, art: CGImage, animated: Bool = true) {
        guard key != wanted?.key else { return }
        wanted = Record(key: key, image: art)
        if blending { lock.lock(); motion.hurry = true; lock.unlock() } else { beginBlend(animated: animated) }
    }

    /// Sets the desk the way it was left. Call before the scene is on screen.
    func restore(_ records: [Record]) {
        guard let last = records.first else { return }
        current = last; wanted = last
        for (i, r) in records.dropFirst().prefix(pile.count).enumerated() { pile[i] = r }
        for (skin, r) in zip([sleeveSkin, labelSkin] + stackSkins, [last, last] + pile) { skin.prepare(r.image); skin.finish() }
        glowTo = Self.rgb(Tex.accent(last.image))
        glow.light?.color = Tex.accent(last.image)
    }

    private func beginBlend(animated: Bool) {
        guard let wanted, wanted.key != current?.key else { return }
        // Each cover on the pile moves down one, and the album just played lands on top.
        // Skipped when the real cover is only replacing its own stand-in after a failed download.
        if let current, current.key != "plain:" + wanted.key {
            pile = [current] + pile.dropLast()
            for (skin, r) in zip(stackSkins, pile) { skin.prepare(r.image) }
        }
        current = wanted
        onAlbumsChanged?([wanted] + pile.filter { !$0.key.isEmpty })
        let art = wanted.image
        sleeveSkin.prepare(art); labelSkin.prepare(art)
        glowFrom = glowTo; glowTo = Self.rgb(Tex.accent(art))
        blending = true
        lock.lock(); motion.blend = animated ? 0 : 1; motion.hurry = false; lock.unlock()
        if !animated { stepBlend(0) }
    }

    /// Main thread, once a blend is complete: start the next if you skipped again meanwhile.
    private func blendEnded() { blending = false; beginBlend(animated: true) }

    private static func rgb(_ c: NSColor) -> SIMD3<Float> {
        let c = c.usingColorSpace(.sRGB) ?? .orange
        return [Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)]
    }

    // MARK: Per-frame motion (render thread)

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt = Float(min(max(time - (lastTime ?? time), 0), 0.05))
        if let l = lastTime { longestGap = max(longestGap, time - l) }
        lastTime = time
        frameCount += 1
        step(dt)
    }

    /// Critically damped spring: eases out of rest and into the target with no overshoot, at any frame rate.
    private func spring(_ x: inout Float, _ v: inout Float, to goal: Float, rate w: Float, _ dt: Float) {
        let d = x - goal, c = v + w * d, e = exp(-w * dt)
        x = goal + (d + c * dt) * e
        v = (v - w * c * dt) * e
    }

    /// One clock for the whole album change: sleeve, label and light together, then the pile just behind.
    private func stepBlend(_ dt: Float) {
        lock.lock()
        guard var t = motion.blend else { lock.unlock(); return }
        t = min(t + dt / (motion.hurry ? 0.7 : 1.5), 1)
        motion.blend = t < 1 ? t : nil
        lock.unlock()
        func ease(_ a: Float, _ b: Float) -> Float { let x = min(max((t - a) / (b - a), 0), 1); return x * x * x * (x * (6 * x - 15) + 10) }
        let k = ease(0, 0.85), pile = ease(0.15, 1)
        sleeveSkin.blend(k); labelSkin.blend(k)
        for s in stackSkins { s.blend(pile) }
        let c = glowFrom + (glowTo - glowFrom) * k
        glow.light?.color = rgb(CGFloat(c.x), CGFloat(c.y), CGFloat(c.z))
        guard t >= 1 else { return }
        for s in [sleeveSkin, labelSkin] + stackSkins { s.finish() }
        DispatchQueue.main.async { self.blendEnded() }
    }

    func step(_ dt: Float) {
        stepBlend(dt)
        lock.lock(); let m = motion; lock.unlock()
        let target: Float = m.playing ? 33.333 / 60 * 2 * .pi : 0
        omega += (target - omega) * (1 - exp(-dt * (m.playing ? 2.2 : 1.6)))
        if !m.playing && omega < 0.01 { omega = 0 }
        angle = (angle - omega * dt).truncatingRemainder(dividingBy: 2 * .pi)
        platter.eulerAngles.y = CGFloat(angle)
        // The breeze follows the platter, so the leaves slow to a stop with the record.
        breeze += dt * omega / (33.333 / 60 * 2 * .pi)
        sway()

        let live = m.position + (m.playing ? Date().timeIntervalSince(m.readAt) : 0)
        let progress = Float(min(max(live / m.duration, 0), 1))
        let wantYaw = armYawFor(radius: m.hasTrack ? 1.43 - 0.83 * progress : 1.88)
        let far = abs(wantYaw - yaw) > 0.02
        let lifted: Float = -0.075
        let wantPitch: Float = !m.playing || far ? lifted : 0
        spring(&pitch, &pitchSpeed, to: wantPitch, rate: 9, dt)
        // Swing only once the needle is clear of the record.
        spring(&yaw, &yawSpeed, to: !far || pitch < lifted * 0.6 ? wantYaw : yaw, rate: 5, dt)
        armYaw.eulerAngles.y = CGFloat(yaw)
        armPitch.eulerAngles.x = CGFloat(pitch)

        if !m.playing && m.blend == nil && omega == 0 && abs(wantYaw - yaw) < 0.0005 && abs(wantPitch - pitch) < 0.0005 { onSettled?() }
    }

    /// Two slow waves per side, out of step, so the movement never visibly repeats.
    private func sway() {
        leftLeaves.eulerAngles.z = CGFloat(0.022 * sin(breeze * 0.55) + 0.010 * sin(breeze * 0.93))
        rightLeaves.eulerAngles.z = CGFloat(0.020 * sin(breeze * 0.47 + 1.3) + 0.010 * sin(breeze * 0.81 + 0.4))
    }

    /// Yaw that puts the stylus at a given radius on the record.
    private func armYawFor(radius r: Float) -> Float {
        let d = SIMD2(discCenter.x - pivot.x, discCenter.z - pivot.z), D = simd_length(d), L = armLength
        let theta = acos(min(max((D * D + L * L - r * r) / (2 * D * L), -1), 1))
        return atan2(d.y, -d.x) + theta - .pi / 2
    }

    // MARK: Building

    private func pbr(_ c: Any, rough: Any = 0.5, metal: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = c; m.roughness.contents = rough; m.metalness.contents = metal
        for p in [m.diffuse, m.roughness, m.normal] { p.mipFilter = .linear; p.maxAnisotropy = 16 }
        return m
    }
    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    private lazy var steel = pbr(rgb(0.93, 0.92, 0.90), rough: 0.27, metal: 1)
    /// Bright metal with a studio-style reflection: dark below, light above, with two crisp window streaks.
    private lazy var chrome: SCNMaterial = {
        let m = pbr(rgb(0.93, 0.92, 0.90), rough: 0.24, metal: 1)
        m.shaderModifiers = [.fragment: Self.polish]
        return m
    }()
    private lazy var brass = pbr(rgb(0.86, 0.62, 0.34), rough: 0.26, metal: 1)
    private lazy var black = pbr(rgb(0.035, 0.034, 0.034), rough: 0.5)

    @discardableResult
    private func add(_ g: SCNGeometry, to p: SCNNode, _ x: Float, _ y: Float, _ z: Float) -> SCNNode {
        let n = SCNNode(geometry: g); n.simdPosition = [x, y, z]; p.addChildNode(n); return n
    }
    private func cyl(_ r: CGFloat, _ h: CGFloat, _ m: SCNMaterial...) -> SCNCylinder {
        let c = SCNCylinder(radius: r, height: h); c.radialSegmentCount = 160; c.materials = m; return c
    }

    private func buildRoom() {
        let root = scene.rootNode
        let wood = pbr(Tex.walnut, rough: Tex.walnutRough)
        let desk = SCNBox(width: 20, height: 0.5, length: 8.4, chamferRadius: 0.04); desk.materials = [wood]
        add(desk, to: root, 0, -0.25, 1.2)
        let plaster = pbr(Tex.plaster, rough: 0.92)
        plaster.normal.contents = Tex.plasterNormal; plaster.normal.intensity = 0.35
        let wall = SCNPlane(width: 24, height: 14); wall.materials = [plaster]
        add(wall, to: root, 0, 4, -3)

        buildLeaves()

        // Words are thrown on the wall as light. Pixel sizes match the images from Tex.
        func words(_ n: SCNNode, _ px: CGSize, width: CGFloat, at p: SIMD3<Float>, in parent: SCNNode) {
            let light = SCNMaterial()
            light.lightingModel = .constant
            light.blendMode = .add
            light.writesToDepthBuffer = false
            light.multiply.contents = rgb(1.0, 0.86, 0.68)
            light.diffuse.mipFilter = .linear
            let plane = SCNPlane(width: width, height: width * px.height / px.width); plane.materials = [light]
            n.geometry = plane
            n.simdPosition = p
            n.castsShadow = false
            n.renderingOrder = 2   // over the leaf shadows
            parent.addChildNode(n)
        }
        root.addChildNode(names)
        words(caption, Tex.captionSize, width: 6.2, at: [0, 3.55, -2.98], in: names)
        words(credit, Tex.creditSize, width: 5.6, at: [0, 4.35, -2.98], in: names)
        credit.opacity = 0
        for v in verses { words(v.node, Tex.verseSize, width: 5.6, at: v.rest, in: root); v.node.opacity = 0 }

        scene.lightingEnvironment.contents = Tex.room
        scene.lightingEnvironment.intensity = 0.75
        scene.background.contents = NSColor.black
    }

    /// Palm shadows in the top corners, clear of the words and the album glow.
    private func buildLeaves() {
        scene.rootNode.addChildNode(leaves)
        // `hinge` is the point in the image the leaves swing around, `at` is where that lands on the wall.
        func corner(_ n: SCNNode, _ px: CGSize, hinge: CGPoint, at p: SIMD3<Float>, _ fronds: [Tex.Frond]) {
            let shade = SCNMaterial()
            shade.lightingModel = .constant
            shade.blendMode = .multiply
            shade.writesToDepthBuffer = false
            shade.diffuse.contents = Tex.leafShadow(px, fronds)
            shade.diffuse.mipFilter = .linear
            let plane = SCNPlane(width: px.width / 100, height: px.height / 100); plane.materials = [shade]
            let sheet = add(plane, to: n, Float(px.width / 2 - hinge.x) / 100, Float(px.height / 2 - hinge.y) / 100, 0)
            sheet.castsShadow = false
            sheet.renderingOrder = 1
            n.simdPosition = p
            leaves.addChildNode(n)
        }
        corner(leftLeaves, CGSize(width: 900, height: 900), hinge: CGPoint(x: 180, y: 530), at: [-8.2, 6.9, -2.99],
               [(160, 450, -0.1, 520, -0.7), (260, 590, -0.5, 420, -0.6)])
        corner(rightLeaves, CGSize(width: 1000, height: 1000), hinge: CGPoint(x: 840, y: 530), at: [8.4, 5.9, -2.99],
               [(840, 310, 2.75, 560, 0.7), (840, 510, 2.95, 620, 0.5), (700, 690, 3.7, 470, 0.6)])
        sway()
    }

    private func buildDeck() {
        deck.simdPosition = [0.05, 0, 0.15]
        scene.rootNode.addChildNode(deck)
        let body = pbr(rgb(0.80, 0.765, 0.71), rough: 0.42)
        body.clearCoat.contents = 0.35; body.clearCoatRoughness.contents = 0.2
        let slab = roundedSlab(4.7, 0.5, 3.7, radius: 0.22, chamfer: 0.045, body)
        slab.simdPosition.y = deckTop - 0.25
        deck.addChildNode(slab)
        for x in [-1.95, 1.95] as [Float] { for z in [-1.45, 1.45] as [Float] { add(cyl(0.2, 0.13, black), to: deck, x, 0.065, z) } }

        platter.simdPosition = [discCenter.x, deckTop, discCenter.z]
        deck.addChildNode(platter)
        let edge = pbr(Tex.strobe, rough: 0.3, metal: 0.9)
        edge.diffuse.contentsTransform = SCNMatrix4MakeScale(18, 1, 1); edge.diffuse.wrapS = .repeat
        add(cyl(1.6, 0.17, edge, steel, steel), to: platter, 0, 0.115, 0)
        add(cyl(1.54, 0.02, black), to: platter, 0, 0.205, 0)
        add(cyl(0.032, 0.16, chrome), to: platter, 0, 0.29, 0)

        let vinyl = pbr(rgb(0.010, 0.010, 0.011), rough: 0.33)
        vinyl.ambientOcclusion.contents = NSColor(white: 0.35, alpha: 1)
        vinyl.shaderModifiers = [.fragment: Self.grooves]
        let c = deck.simdPosition + discCenter
        vinyl.setValue(NSValue(scnVector3: SCNVector3(c)), forKey: "discCenter")
        add(cyl(1.5, 0.022, vinyl), to: disc, 0, 0.227, 0)
        let rim = SCNPlane(width: 1.1, height: 1.1)
        rim.cornerRadius = 0.55; rim.cornerSegmentCount = 48; rim.materials = [pbr(rgb(0.80, 0.74, 0.64), rough: 0.6)]
        add(rim, to: disc, 0, 0.2395, 0).eulerAngles.x = -.pi / 2
        let paper = SCNPlane(width: 1.02, height: 1.02)
        paper.cornerRadius = 0.51; paper.cornerSegmentCount = 48; paper.materials = [labelSkin.material]
        add(paper, to: disc, 0, 0.2425, 0).eulerAngles.x = -.pi / 2
        platter.addChildNode(disc)

        // Power dot, speed knob
        let lit = pbr(rgb(1, 0.35, 0.08)); lit.emission.contents = rgb(1, 0.36, 0.08); lit.emission.intensity = 2.5
        add(cyl(0.035, 0.02, lit), to: deck, -2.08, deckTop + 0.01, 1.55)
        add(cyl(0.17, 0.09, chrome), to: deck, 1.98, deckTop + 0.045, 1.42)
        add(cyl(0.012, 0.01, black), to: deck, 1.98, deckTop + 0.095, 1.31)
    }

    private func buildArm() {
        let base = SCNNode(); base.simdPosition = [pivot.x, deckTop, pivot.z]
        deck.addChildNode(base)
        add(cyl(0.36, 0.06, chrome), to: base, 0, 0.03, 0)
        add(cyl(0.24, 0.22, black), to: base, 0, 0.17, 0)
        base.addChildNode(armYaw)
        add(cyl(0.15, 0.14, chrome), to: armYaw, 0, 0.35, 0)
        armPitch.simdPosition = [0, 0.45, 0]
        armYaw.addChildNode(armPitch)

        // Gentle S, ending exactly at the stylus so the geometry in armYawFor holds.
        let L = armLength
        let path: [SIMD3<Float>] = (0...60).map { i in
            let t = Float(i) / 60
            let bend = Tex.smooth(0.12, 0.45, t) * (1 - Tex.smooth(0.6, 0.98, t))
            return [0.17 * bend, -0.045 * t, 0.02 + (L - 0.2) * t]
        }
        add(tube(path, radius: 0.036, chrome), to: armPitch, 0, 0, 0)
        let hinge = add(cyl(0.085, 0.24, chrome), to: armPitch, 0, 0, 0); hinge.eulerAngles.z = .pi / 2
        let rear = add(cyl(0.032, 0.5, chrome), to: armPitch, 0, 0, -0.22); rear.eulerAngles.x = .pi / 2
        let weight = SCNCylinder(radius: 0.15, height: 0.26); weight.radialSegmentCount = 96; weight.materials = [black, chrome, chrome]
        add(weight, to: armPitch, 0, 0, -0.42).eulerAngles.x = .pi / 2

        let head = SCNNode(); head.simdPosition = [0, -0.05, L - 0.12]; head.eulerAngles.y = -0.38
        armPitch.addChildNode(head)
        let shell = SCNBox(width: 0.17, height: 0.03, length: 0.4, chamferRadius: 0.012); shell.materials = [black]
        add(shell, to: head, 0, 0, 0)
        let cart = SCNBox(width: 0.13, height: 0.1, length: 0.22, chamferRadius: 0.015)
        cart.materials = [pbr(rgb(0.80, 0.26, 0.10), rough: 0.4)]
        add(cart, to: head, 0, -0.065, 0.05)
        let needle = SCNCone(topRadius: 0.016, bottomRadius: 0.004, height: 0.055); needle.materials = [chrome]
        add(needle, to: head, 0, -0.137, 0.12)
        let lift = SCNCapsule(capRadius: 0.011, height: 0.22); lift.materials = [chrome]
        let l = add(lift, to: head, 0.15, 0.02, 0.1); l.eulerAngles.z = .pi / 2 + 0.25
    }

    private func buildSleeve() {
        let group = SCNNode(); group.simdPosition = [-3.95, 0, -0.75]; group.eulerAngles.y = 0.30
        scene.rootNode.addChildNode(group)
        let wood = pbr(Tex.walnut, rough: 0.45)
        let ledge = SCNBox(width: 3.3, height: 0.16, length: 0.62, chamferRadius: 0.025); ledge.materials = [wood]
        add(ledge, to: group, 0, 0.08, 0)
        let lip = SCNBox(width: 3.3, height: 0.12, length: 0.08, chamferRadius: 0.02); lip.materials = [wood]
        add(lip, to: group, 0, 0.2, 0.25)
        group.addChildNode(sleeve)
        let lean = SCNNode(); lean.simdPosition = [0, 0.16, 0.13]; lean.eulerAngles.x = -0.13
        sleeve.addChildNode(lean)
        let card = pbr(rgb(0.80, 0.77, 0.71), rough: 0.8)
        let box = SCNBox(width: 3.1, height: 3.1, length: 0.045, chamferRadius: 0)
        box.materials = [sleeveSkin.material, card, card, card, card, card]
        add(box, to: lean, 0, 1.55, 0)
    }

    private func buildLamp() {
        let lamp = SCNNode(); lamp.simdPosition = [4.05, 0, -1.55]
        scene.rootNode.addChildNode(lamp)
        lamp.addChildNode(SCNNode(geometry: lathe(
            [[0, 0], [0.70, 0], [0.72, 0.03], [0.70, 0.07], [0.45, 0.12], [0.16, 0.22], [0.10, 0.45], [0.09, 1.2], [0.10, 1.9], [0.14, 2.05]], brass)))
        let glass = pbr(rgb(0.10, 0.08, 0.07), rough: 0.22)
        glass.emission.contents = Tex.image(8, 256) { _, v in
            // brightest near the bulb at the bottom of the shade
            let g = Tex.smooth(-0.35, 0.95, v)
            return [0.55 + 0.45 * g, 0.32 + 0.47 * g, 0.13 + 0.43 * g]
        }
        glass.emission.intensity = 1.85
        var dome: [SIMD2<Float>] = [[0.12, 1.96], [0.95, 1.92], [1.12, 1.97]]
        for i in 0...24 { let a = Float(i) / 24 * .pi / 2; dome.append([1.15 * cos(a), 2.02 + 0.88 * sin(a)]) }
        let shade = SCNNode(geometry: lathe(dome, glass)); shade.castsShadow = false
        lamp.addChildNode(shade)

        // Its thin stem only smears on the wall behind.
        lamp.enumerateHierarchy { n, _ in n.castsShadow = false }

        let bulb = SCNNode(); bulb.simdPosition = [0, 2.0, 0.9]
        let l = SCNLight(); l.type = .omni; l.color = rgb(1.0, 0.74, 0.47); l.intensity = 40
        l.attenuationStartDistance = 0.6; l.attenuationEndDistance = 11; l.attenuationFalloffExponent = 2
        bulb.light = l; lamp.addChildNode(bulb)
    }

    /// Flat pile that collects the covers of albums you just played.
    private func buildStack() {
        let g = SCNNode(); g.simdPosition = [4.5, 0, 0.95]
        scene.rootNode.addChildNode(g)
        let card = pbr(rgb(0.78, 0.74, 0.67), rough: 0.8)
        for (i, turn) in ([0.16, -0.10, 0.34] as [CGFloat]).enumerated() {
            let b = SCNBox(width: 2.7, height: 0.045, length: 2.7, chamferRadius: 0); b.materials = [card, card, card, card, stackSkins[i].material, card]
            add(b, to: g, Float(i) * 0.05, 0.12 - Float(i) * 0.048, 0).eulerAngles.y = turn
        }
    }

    private func buildLights() {
        let key = SCNNode()
        let k = SCNLight(); k.type = .spot; k.color = rgb(1.0, 0.80, 0.58); k.intensity = 272
        k.spotInnerAngle = 0; k.spotOuterAngle = 125
        k.attenuationStartDistance = 3; k.attenuationEndDistance = 22; k.attenuationFalloffExponent = 1.5
        k.castsShadow = true; k.shadowMode = .deferred; k.shadowSampleCount = 16; k.shadowRadius = 8
        k.shadowMapSize = CGSize(width: 2048, height: 2048); k.shadowColor = NSColor(white: 0, alpha: 0.8)
        k.zNear = 1; k.zFar = 25; k.shadowBias = 4; k.forcesBackFaceCasters = true
        key.light = k; key.simdPosition = [4.6, 6.6, 3.2]; key.simdLook(at: [-0.6, 0.2, 0])
        scene.rootNode.addChildNode(key)

        // Hidden strip behind the sleeve, tinted by the album.
        let g = SCNLight(); g.type = .omni; g.color = NSColor.orange; g.intensity = 80
        g.attenuationStartDistance = 0.4; g.attenuationEndDistance = 8; g.attenuationFalloffExponent = 2
        glow.light = g; glow.simdPosition = [-4.2, 1.6, -1.8]
        scene.rootNode.addChildNode(glow)
    }

    private func buildCamera() {
        let c = SCNCamera()
        c.projectionDirection = .horizontal; c.fieldOfView = 59
        c.zNear = 0.5; c.zFar = 60
        c.wantsHDR = true; c.wantsExposureAdaptation = false; c.exposureOffset = 0
        c.bloomIntensity = 0.55; c.bloomThreshold = 0.85; c.bloomBlurRadius = 18
        c.screenSpaceAmbientOcclusionIntensity = 1.1; c.screenSpaceAmbientOcclusionRadius = 0.35
        c.screenSpaceAmbientOcclusionBias = 0.02
        c.vignettingIntensity = 0.7; c.vignettingPower = 0.7
        c.saturation = 1.05; c.contrast = 0
        camera.camera = c
        camera.simdPosition = [0, 3.7, 10.6]; camera.simdLook(at: [0, 1.62, -0.4])
        scene.rootNode.addChildNode(camera)
    }

    private static let polish = """
    #pragma body
    float3 R = (scn_frame.inverseViewTransform * float4(reflect(-_surface.view, _surface.normal), 0.0)).xyz;
    float sky = smoothstep(-0.15, 0.75, R.y);
    float lamp = smoothstep(0.80, 0.97, dot(R, normalize(float3(0.75, 0.55, -0.20))));
    float pane = smoothstep(0.86, 0.93, dot(R, normalize(float3(-0.55, 0.60, 0.58))));
    float3 c = mix(float3(0.030, 0.021, 0.015), float3(0.30, 0.245, 0.195), sky);
    c += lamp * float3(0.75, 0.54, 0.33) + pane * float3(0.42, 0.42, 0.44);
    _output.color.rgb = _output.color.rgb * 0.55 + c * (0.35 + 0.65 * _surface.ambientOcclusion);
    """

    /// Fine grooves catch light in streaks that stay put while the record turns.
    private static let grooves = """
    #pragma arguments
    float3 discCenter;
    #pragma body
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 eye = (scn_frame.inverseViewTransform * float4(0.0, 0.0, 0.0, 1.0)).xyz;
    float2 d = wp.xz - discCenter.xz;
    float r = length(d);
    float3 T = normalize(float3(-d.y, 0.0, d.x));
    float3 V = normalize(eye - wp);
    float ring = fract(sin(floor(r * 70.0) * 12.9898) * 43758.5453);
    float gap = smoothstep(0.0, 0.012, abs(fract(r * 4.3) - 0.5) / 4.3);
    float mask = smoothstep(0.55, 0.60, r) * (1.0 - smoothstep(1.455, 1.475, r)) * gap;
    float3 H1 = normalize(normalize(float3(4.05, 2.4, -1.3) - wp) + V);
    float3 H2 = normalize(normalize(float3(-5.0, 5.0, 3.0) - wp) + V);
    float a = dot(T, H1), b = dot(T, H2);
    float s1 = pow(max(0.0, 1.0 - a * a), 160.0), s2 = pow(max(0.0, 1.0 - b * b), 90.0);
    _output.color.rgb *= float3(0.15, 0.14, 0.19);
    _output.color.rgb += mask * (0.55 + 0.45 * ring) * (s1 * float3(0.42, 0.27, 0.15) + s2 * float3(0.07, 0.08, 0.10));
    """
}
