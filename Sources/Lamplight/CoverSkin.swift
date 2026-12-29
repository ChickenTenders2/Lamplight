import SceneKit

/// A surface showing album art that can dissolve straight into another cover.
/// Holds two images and blends between them, so nothing ever fades to empty or pops when the blend ends.
final class CoverSkin {
    let material = SCNMaterial()
    private var next: CGImage?
    private var onB = false

    init(_ image: CGImage, roughness: CGFloat, glow: Float = 0) {
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor.white
        material.roughness.contents = roughness
        material.metalness.contents = 0
        material.emission.contents = NSColor.black
        material.shaderModifiers = [.surface: """
        #pragma arguments
        texture2d<float> artA;
        texture2d<float> artB;
        float artMix;
        float artGlow;
        #pragma body
        constexpr sampler artSampler(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(16));
        float2 artUV = _surface.diffuseTexcoord;
        float3 art = mix(artA.sample(artSampler, artUV).rgb, artB.sample(artSampler, artUV).rgb, artMix);
        _surface.diffuse = float4(art, 1.0);
        _surface.emission = float4(art * artGlow, 1.0);
        """]
        material.setValue(glow, forKey: "artGlow")
        put(image, "artA"); put(image, "artB")
        material.setValue(Float(0), forKey: "artMix")
    }

    private func put(_ i: CGImage, _ slot: String) {
        let p = SCNMaterialProperty(contents: i)
        p.mipFilter = .linear
        material.setValue(p, forKey: slot)
    }

    /// Loads the hidden slot; nothing changes on screen until `blend`.
    func prepare(_ i: CGImage) { next = i; put(i, onB ? "artA" : "artB") }
    func blend(_ t: Float) { if next != nil { material.setValue(onB ? 1 - t : t, forKey: "artMix") } }
    func finish() {
        guard next != nil else { return }
        blend(1); next = nil; onB.toggle()
    }
}
