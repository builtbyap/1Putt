import CoreGraphics
import Foundation
import Metal
import RealityKit
import UIKit

/// The ground's painted picture with fine blades of grass repeated over it. The picture alone
/// is a quarter meter per pixel, which is soft beside the ball.
enum GroundMaterial {
    /// Meters covered by one repeat of the blades.
    static let detailMeters: Float = 3

    private static var graph: ShaderGraphMaterial?
    private static var detail: TextureResource?

    static func make(picture: CGImage, size: CGSize) async throws -> any Material {
        let texture = try await TextureResource(image: picture, options: .init(semantic: .color))
        do {
            if graph == nil {
                graph = try await ShaderGraphMaterial(named: "/Root/Ground", from: Data(source.utf8))
                let tile = try await Task.detached { try GroundPainter.bladeTile() }.value
                if let image = CGImage.rgba(tile.pixels, width: tile.width, height: tile.height) {
                    detail = try await TextureResource(image: image, options: .init(semantic: .raw))
                }
            }
            if var material = graph, let detail {
                try material.setParameter(name: "picture", value: .textureResource(texture))
                try material.setParameter(name: "detail", value: .textureResource(detail))
                try material.setParameter(name: "repeats", value: .simd2Float(
                    SIMD2(Float(size.width), Float(size.height)) / detailMeters
                ))
                return material
            }
        } catch {
            print("Ground detail unavailable: \(error)")
        }
        return plain(texture)
    }

    /// The same picture without the blades, if the shader graph can't load.
    private static func plain(_ texture: TextureResource) -> any Material {
        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        sampler.maxAnisotropy = 8
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(texture, sampler: .init(sampler)))
        // This material counts v from the bottom of the picture, the shader graph from the top.
        material.textureCoordinateTransform = .init(offset: SIMD2(0, 1), scale: SIMD2(1, -1))
        material.roughness = 0.9
        material.metallic = 0.0
        material.specular = 0.2
        return material
    }

    /// picture x detail x 2, so the tile's mid gray leaves the picture unchanged.
    private static let source = """
    #usda 1.0
    (
        defaultPrim = "Root"
        metersPerUnit = 1
        upAxis = "Y"
    )

    def Xform "Root"
    {
        def Material "Ground"
        {
            asset inputs:picture (
                colorSpace = "srgb_texture"
            )
            asset inputs:detail (
                colorSpace = "raw"
            )
            float2 inputs:repeats = (100, 100)
            token outputs:mtlx:surface.connect = </Root/Ground/Surface.outputs:out>

            def Shader "Coordinates"
            {
                uniform token info:id = "ND_texcoord_vector2"
                float2 outputs:out
            }

            def Shader "Repeat"
            {
                uniform token info:id = "ND_multiply_vector2"
                float2 inputs:in1.connect = </Root/Ground/Coordinates.outputs:out>
                float2 inputs:in2.connect = </Root/Ground.inputs:repeats>
                float2 outputs:out
            }

            def Shader "Picture"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:picture>
                float2 inputs:texcoord.connect = </Root/Ground/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }

            def Shader "Detail"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:detail>
                float2 inputs:texcoord.connect = </Root/Ground/Repeat.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }

            def Shader "Blend"
            {
                uniform token info:id = "ND_multiply_color3"
                color3f inputs:in1.connect = </Root/Ground/Picture.outputs:out>
                color3f inputs:in2.connect = </Root/Ground/Detail.outputs:out>
                color3f outputs:out
            }

            def Shader "Double"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Ground/Blend.outputs:out>
                float inputs:in2 = 2
                color3f outputs:out
            }

            def Shader "Surface"
            {
                uniform token info:id = "ND_realitykit_pbr_surfaceshader"
                color3f inputs:baseColor.connect = </Root/Ground/Double.outputs:out>
                float inputs:roughness = 0.9
                float inputs:metallic = 0
                float inputs:specular = 0.2
                token outputs:out
            }
        }
    }
    """
}
