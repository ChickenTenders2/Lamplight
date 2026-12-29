// Draws Lamplight's icon: a lampshade that is also half a record.
// Run: swift Icon/make-icon.swift   (writes Icon/AppIcon.icns)
import SwiftUI
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255, a])!
}
func gradient(_ c: [CGColor], _ at: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: space, colors: c as CFArray, locations: at)! }

func draw(_ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(px) / 1024
    c.scaleBy(x: k, y: k)
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.addPath(RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: plate).cgPath); c.clip()

    // Dark room, warmed by the lamp
    c.drawLinearGradient(gradient([hex(0x3A2016), hex(0x170B07)], [0, 1]), start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    let hub = CGPoint(x: 512, y: 482), r: CGFloat = 278
    c.drawRadialGradient(gradient([hex(0xFF9A3D, 0.62), hex(0xF07A22, 0.24), hex(0xF07A22, 0)], [0, 0.5, 1]),
                         startCenter: hub, startRadius: 0, endCenter: hub, endRadius: 560, options: [])

    // Stem and base
    let metal = gradient([hex(0xF2C27E), hex(0xA9662F)], [0, 1]), w: CGFloat = px <= 64 ? 40 : 28
    let foot: CGFloat = px <= 64 ? 46 : 34, bottom: CGFloat = 252
    c.saveGState()
    c.addRect(CGRect(x: 512 - w / 2, y: bottom, width: w, height: hub.y - bottom))
    c.addPath(CGPath(roundedRect: CGRect(x: 512 - 122, y: bottom, width: 244, height: foot), cornerWidth: foot / 2, cornerHeight: foot / 2, transform: nil))
    c.clip()
    c.drawLinearGradient(metal, start: CGPoint(x: 0, y: hub.y), end: CGPoint(x: 0, y: bottom), options: [])
    c.restoreGState()

    // Shade: the top half of a record
    func half(_ r: CGFloat) -> CGPath {
        let p = CGMutablePath(); p.addArc(center: hub, radius: r, startAngle: 0, endAngle: .pi, clockwise: false); p.closeSubpath(); return p
    }
    c.saveGState()
    c.setShadow(offset: .zero, blur: 120 * k, color: hex(0xFFB259, 0.85))
    c.setFillColor(hex(0xFFC878)); c.addPath(half(r)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(half(r)); c.clip()
    c.drawRadialGradient(gradient([hex(0xFFF4DC), hex(0xFFE2AE), hex(0xFFB65C)], [0, 0.45, 1]),
                         startCenter: hub, startRadius: 0, endCenter: hub, endRadius: r, options: [])
    c.setStrokeColor(hex(0xC26A1E, 0.42)); c.setLineWidth(px <= 64 ? 9 : 5)      // fewer, bolder grooves when small
    for g in stride(from: CGFloat(142), through: 250, by: px <= 64 ? 54 : 27) {
        c.addArc(center: hub, radius: g, startAngle: 0, endAngle: .pi, clockwise: false); c.strokePath()
    }
    c.setFillColor(hex(0xD8431A)); c.addPath(half(98)); c.fillPath()
    c.setFillColor(hex(0x2A120A)); c.addPath(half(17)); c.fillPath()
    c.restoreGState()

    return c.makeImage()!
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
// Nothing under 64 px: the plate's edge blurs there and macOS 26 mistakes it for an odd shape and frames it in grey.
for pt in [32, 128, 256, 512] { for s in [1, 2] where pt * s >= 64 {
    let png = NSBitmapImageRep(cgImage: draw(pt * s)).representation(using: .png, properties: [:])!
    try png.write(to: set.appending(path: "icon_\(pt)x\(pt)\(s == 2 ? "@2x" : "").png"))
} }
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", here.appending(path: "AppIcon.icns").path]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
print(p.terminationStatus == 0 ? "wrote Icon/AppIcon.icns" : "iconutil failed"); exit(p.terminationStatus)
