import SceneKit

func mesh(_ v: [SIMD3<Float>], _ n: [SIMD3<Float>], uv: [CGPoint] = [], _ idx: [Int32], _ m: SCNMaterial) -> SCNGeometry {
    let g = SCNGeometry(
        sources: [SCNGeometrySource(vertices: v.map { SCNVector3($0) }), SCNGeometrySource(normals: n.map { SCNVector3($0) })]
            + (uv.isEmpty ? [] : [SCNGeometrySource(textureCoordinates: uv)]),
        elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    g.materials = [m]
    return g
}

private func grid(rows: Int, cols: Int, flipped: Bool = false) -> [Int32] {
    var out: [Int32] = []
    for i in 0..<(rows - 1) { for j in 0..<(cols - 1) {
        let a = Int32(i * cols + j), b = a + 1, c = a + Int32(cols), d = c + 1
        out += flipped ? [a, b, c, b, d, c] : [a, c, b, b, c, d]
    } }
    return out
}

/// Revolves a (radius, height) profile, listed bottom to top, around Y.
func lathe(_ p: [SIMD2<Float>], _ m: SCNMaterial, segments: Int = 96) -> SCNGeometry {
    var v: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], uv: [CGPoint] = []
    for i in p.indices {
        let t = p[min(i + 1, p.count - 1)] - p[max(i - 1, 0)]
        let out = simd_length(t) > 0 ? simd_normalize(SIMD2(t.y, -t.x)) : SIMD2(1, 0)
        for s in 0...segments {
            let a = Float(s) / Float(segments) * 2 * .pi
            v.append([p[i].x * cos(a), p[i].y, p[i].x * sin(a)])
            n.append([out.x * cos(a), out.y, out.x * sin(a)])
            uv.append(CGPoint(x: Double(s) / Double(segments), y: 1 - Double(i) / Double(p.count - 1)))
        }
    }
    m.isDoubleSided = true
    return mesh(v, n, uv: uv, grid(rows: p.count, cols: segments + 1), m)
}

/// Sweeps a circle along a path lying in the XZ plane.
func tube(_ p: [SIMD3<Float>], radius: Float, _ m: SCNMaterial) -> SCNGeometry {
    let seg = 20
    var v: [SIMD3<Float>] = [], n: [SIMD3<Float>] = []
    for i in p.indices {
        let t = simd_normalize(p[min(i + 1, p.count - 1)] - p[max(i - 1, 0)])
        let up = SIMD3<Float>(0, 1, 0), side = simd_normalize(simd_cross(up, t))
        for s in 0...seg {
            let a = Float(s) / Float(seg) * 2 * .pi
            let d = side * cos(a) + up * sin(a)
            v.append(p[i] + d * radius); n.append(d)
        }
    }
    m.isDoubleSided = true
    return mesh(v, n, grid(rows: p.count, cols: seg + 1, flipped: true), m)
}

/// Box with rounded vertical corners, centred on its node.
func roundedSlab(_ w: CGFloat, _ h: CGFloat, _ d: CGFloat, radius: CGFloat, chamfer: CGFloat, _ m: SCNMaterial) -> SCNNode {
    let path = NSBezierPath(roundedRect: NSRect(x: -w / 2, y: -d / 2, width: w, height: d), xRadius: radius, yRadius: radius)
    path.flatness = 0.002
    let s = SCNShape(path: path, extrusionDepth: h)
    s.chamferRadius = chamfer
    s.materials = [m]
    let inner = SCNNode(geometry: s)
    inner.eulerAngles.x = -.pi / 2
    let n = SCNNode(); n.addChildNode(inner)
    return n
}
