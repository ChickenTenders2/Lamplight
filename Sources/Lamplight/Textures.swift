import AppKit
import CoreImage
import simd

/// Everything here is generated in code, so the app ships with no image assets.
enum Tex {
    typealias RGB = SIMD3<Float>

    static func hash(_ x: Int, _ y: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263)
        h = (h ^ (h >> 13)) &* 1274126177
        return Float((h ^ (h >> 16)) & 0xFFFFFF) / Float(0xFFFFFF)
    }
    static func noise(_ x: Float, _ y: Float) -> Float {
        let xi = floor(x), yi = floor(y), i = Int(xi), j = Int(yi)
        var u = x - xi, v = y - yi
        u = u * u * (3 - 2 * u); v = v * v * (3 - 2 * v)
        let a = hash(i, j), b = hash(i + 1, j), c = hash(i, j + 1), d = hash(i + 1, j + 1)
        return (a + (b - a) * u) * (1 - v) + (c + (d - c) * u) * v
    }
    static func fbm(_ x: Float, _ y: Float, _ oct: Int = 4) -> Float {
        var s: Float = 0, a: Float = 0.5, f: Float = 1
        for _ in 0..<oct { s += a * noise(x * f, y * f); a *= 0.5; f *= 2.03 }
        return s
    }
    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t)
    }

    static func image(_ w: Int, _ h: Int, _ f: @escaping (Float, Float) -> RGB) -> CGImage {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        px.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let b = buf
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    let c = simd_clamp(f(Float(x) / Float(w), Float(y) / Float(h)), RGB(repeating: 0), RGB(repeating: 1)) * 255
                    let i = (y * w + x) * 4
                    b[i] = UInt8(c.x); b[i + 1] = UInt8(c.y); b[i + 2] = UInt8(c.z)
                }
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }

    private static func grain(_ u: Float, _ v: Float) -> (tone: Float, pore: Float) {
        let warp = fbm(u * 2.2, v * 5, 4)
        let rings = 0.5 + 0.5 * sin((v * 16 + warp * 9) * 2.4)
        let fibre = fbm(u * 14, v * 330, 3)
        let pore = smooth(0.74, 0.95, noise(u * 90, v * 640))
        return (rings * 0.42 + fibre * 0.65 + warp * 0.25, pore)
    }
    static let walnut = image(2560, 1280) { u, v in
        let g = grain(u, v)
        let c = RGB(0.17, 0.085, 0.05) + (RGB(0.47, 0.27, 0.16) - RGB(0.17, 0.085, 0.05)) * min(g.tone, 1)
        return c * (1 - 0.25 * g.pore)
    }
    static let walnutRough = image(1280, 640) { u, v in
        let g = grain(u, v)
        return RGB(repeating: 0.40 + 0.10 * g.tone + 0.10 * g.pore)
    }
    static let plaster = image(1536, 1024) { u, v in
        let n = fbm(u * 7, v * 5, 5), f = fbm(u * 120, v * 80, 2)
        return RGB(0.66, 0.55, 0.47) * (0.86 + 0.18 * n + 0.07 * f)
    }
    static let plasterNormal: CGImage = {
        func h(_ u: Float, _ v: Float) -> Float { fbm(u * 60, v * 40, 4) + 0.4 * fbm(u * 9, v * 6, 3) }
        return image(1536, 1024) { u, v in
            let e: Float = 1 / 1536
            let n = simd_normalize(RGB((h(u - e, v) - h(u + e, v)) * 1.6, (h(u, v - e) - h(u, v + e)) * 1.6, 1))
            return n * 0.5 + 0.5
        }
    }()
    /// Strobe dots around the platter edge.
    static let strobe = image(512, 128) { u, v in
        let row = v * 3, x = (u * 8).truncatingRemainder(dividingBy: 1) - 0.5, y = row.truncatingRemainder(dividingBy: 1) - 0.5
        let d = smooth(0.34, 0.28, abs(x)) * smooth(0.30, 0.22, abs(y))
        return RGB(repeating: 0.30 + 0.55 * d)
    }
    /// A dim room with two soft sources, for reflections.
    static let room = image(1024, 512) { u, v in
        func box(_ cu: Float, _ cv: Float, _ w: Float, _ h: Float, _ s: Float) -> Float {
            smooth(w + s, w, abs(u - cu)) * smooth(h + s, h, abs(v - cv))
        }
        var c = RGB(0.24, 0.18, 0.145) * (1.2 - 0.9 * v)
        c += RGB(1.0, 0.80, 0.58) * box(0.80, 0.34, 0.09, 0.14, 0.06)
        c += RGB(0.62, 0.66, 0.78) * box(0.20, 0.30, 0.10, 0.15, 0.03)
        c += RGB(0.85, 0.70, 0.55) * 0.6 * box(0.5, 0.06, 0.5, 0.03, 0.06)
        return c
    }
    /// Shown when a track has no artwork, and as the starter stack.
    static func cover(_ seed: Int) -> CGImage {
        let pal: [(RGB, RGB, RGB)] = [
            (RGB(0.86, 0.80, 0.68), RGB(0.78, 0.33, 0.18), RGB(0.16, 0.17, 0.20)),
            (RGB(0.13, 0.22, 0.27), RGB(0.86, 0.62, 0.30), RGB(0.80, 0.76, 0.66)),
            (RGB(0.42, 0.13, 0.12), RGB(0.88, 0.74, 0.56), RGB(0.12, 0.09, 0.09))]
        let (bg, a, b) = pal[seed % 3]
        return image(640, 640) { u, v in
            let d = simd_length(SIMD2(u - 0.5, v - 0.44))
            var c = bg
            if d < 0.30 { c = a }
            if d < 0.30 && Int(v * 26) % 2 == 0 && v > 0.44 { c = bg }
            if v > 0.86 && v < 0.875 && u > 0.1 && u < 0.9 { c = b }
            return c * (0.94 + 0.1 * noise(u * 300, v * 300))
        }
    }

    // MARK: Leaf shadows, dark on white so they can be multiplied over the wall

    /// Where a frond starts, which way it heads, how long it is and how much it curls. 100 px = 1 unit of wall.
    typealias Frond = (x: CGFloat, y: CGFloat, angle: CGFloat, length: CGFloat, curl: CGFloat)

    static func leafShadow(_ size: CGSize, _ fronds: [Frond]) -> CGImage {
        let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(CGColor(srgbRed: 0.80, green: 0.75, blue: 0.73, alpha: 1))
        let steps = 13
        for f in fronds {
            var p = CGPoint(x: f.x, y: f.y), a = f.angle
            for i in 0..<steps {
                let t = CGFloat(i) / CGFloat(steps - 1), stride = f.length / CGFloat(steps)
                a += f.curl / CGFloat(steps)
                p.x += cos(a) * stride; p.y += sin(a) * stride
                let leaflet = f.length * 0.46 * sin(.pi * (0.12 + 0.85 * t))
                for side in [-1, 1] as [CGFloat] {
                    c.saveGState()
                    c.translateBy(x: p.x, y: p.y); c.rotate(by: a + side * (1.05 - 0.5 * t))
                    c.fillEllipse(in: CGRect(x: 0, y: -f.length * 0.013, width: leaflet, height: f.length * 0.026))
                    c.restoreGState()
                }
            }
        }
        let sharp = c.makeImage()!, i = CIImage(cgImage: sharp)
        return CIContext().createCGImage(i.clampedToExtent().applyingGaussianBlur(sigma: 4).cropped(to: i.extent), from: i.extent) ?? sharp
    }

    // MARK: Words, drawn white on a transparent background

    static let captionSize = CGSize(width: 2400, height: 520)
    static let creditSize = CGSize(width: 2400, height: 110)
    static let verseSize = CGSize(width: 2400, height: 860)

    private static func words(_ size: CGSize, _ draw: () -> Void) -> CGImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }
    private static func serif(_ size: CGFloat) -> NSFont {
        let d = NSFont.systemFont(ofSize: size, weight: .regular).fontDescriptor
        return NSFont(descriptor: (d.withDesign(.serif) ?? d).withSymbolicTraits(.italic), size: size) ?? .systemFont(ofSize: size)
    }
    private static func styled(_ s: String, _ font: NSFont, alpha: CGFloat = 1, kern: CGFloat = 0, wrap: Bool = false) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center; para.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        para.lineHeightMultiple = wrap ? 0.95 : 1
        return NSAttributedString(string: s, attributes: [.font: font, .kern: kern, .paragraphStyle: para,
                                                          .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
    }

    static func caption(_ title: String, _ sub: String) -> CGImage {
        words(captionSize) {
            let w = captionSize.width
            var size: CGFloat = 190
            while size > 96, styled(title, serif(size)).size().width > w - 80 { size -= 6 }
            styled(title, serif(size)).draw(in: NSRect(x: 30, y: 185, width: w - 60, height: size * 1.3))
            styled(sub.uppercased(), .systemFont(ofSize: 58, weight: .medium), alpha: 0.72, kern: 15)
                .draw(in: NSRect(x: 30, y: 70, width: w - 60, height: 90))
        }
    }
    /// One small line, shown above the lyrics.
    static func credit(_ title: String, _ sub: String) -> CGImage {
        words(creditSize) {
            styled("\(title)  ·  \(sub)".uppercased(), .systemFont(ofSize: 56, weight: .medium), alpha: 0.8, kern: 12)
                .draw(in: NSRect(x: 30, y: 18, width: creditSize.width - 60, height: 76))
        }
    }
    /// The line being sung, up to two rows, with the next one dim underneath.
    static func verse(_ now: String, _ next: String) -> CGImage {
        words(verseSize) {
            let box = NSSize(width: verseSize.width - 60, height: .greatestFiniteMagnitude)
            let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            var size: CGFloat = 176, h: CGFloat = 0
            while true {
                h = styled(now, serif(size), wrap: true).boundingRect(with: box, options: opts).height
                if h < size * 2.7 || size < 90 { break }
                size -= 8
            }
            if now.isEmpty { h = size * 1.2 }
            let top = verseSize.height - 20
            styled(now, serif(size), wrap: true).draw(with: NSRect(x: 30, y: top - h, width: box.width, height: h), options: opts)
            styled(next, serif(92), alpha: 0.36).draw(in: NSRect(x: 30, y: top - h - 175, width: box.width, height: 125))
        }
    }

    /// Unpacks a compressed image now, on this thread, instead of during the first frame that shows it.
    static func decoded(_ i: CGImage) -> CGImage {
        guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return i }
        c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return c.makeImage() ?? i
    }

    /// The colour the cover would throw on the wall: whichever family of neighbouring hues fills the most of it.
    /// Judging families keeps a sky of drifting pinks from losing to a few letters in one pure yellow.
    /// Warm amber for greyscale art.
    static func accent(_ img: CGImage) -> NSColor {
        let n = 32, bins = 36
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .orange }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        // Per hue: weight, and the weighted direction around the colour wheel and saturation.
        var weight = [Float](repeating: 0, count: bins), sat = weight, x = weight, y = weight
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            let h = Float(c.hueComponent), s = Float(c.saturationComponent), b = Float(c.brightnessComponent)
            guard s > 0.18, b > 0.15 else { continue }
            let w = s.squareRoot() * b, k = min(Int(h * Float(bins)), bins - 1)   // area counts for more than purity
            weight[k] += w; sat[k] += w * s; x[k] += w * cos(h * 2 * .pi); y[k] += w * sin(h * 2 * .pi)
        }
        func family(_ v: [Float], _ k: Int) -> Float { (-2...2).reduce(0) { $0 + v[(k + $1 + bins) % bins] * [1, 0.8, 0.4][abs($1)] } }
        let top = (0..<bins).max { family(weight, $0) < family(weight, $1) }!, w = family(weight, top)
        guard w > 8 else { return NSColor(hue: 0.07, saturation: 0.6, brightness: 1, alpha: 1) }
        let hue = (atan2(family(y, top), family(x, top)) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
        let s = min(max(family(sat, top) / w * 1.25, 0.68), 0.82)
        let c = NSColor(hue: CGFloat(hue), saturation: CGFloat(s), brightness: 1, alpha: 1).usingColorSpace(.sRGB)!
        // Yellows and cyans look far brighter than blues at the same strength, so even them out.
        let luma = 0.2126 * pow(c.redComponent, 2.2) + 0.7152 * pow(c.greenComponent, 2.2) + 0.0722 * pow(c.blueComponent, 2.2)
        let k = min(max(pow(0.45 / luma, 0.4), 0.75), 1)
        return NSColor(srgbRed: c.redComponent * k, green: c.greenComponent * k, blue: c.blueComponent * k, alpha: 1)
    }
}
