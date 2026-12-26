import CoreGraphics
import Foundation
import RealityKit
import UIKit

/// Bunker sand stays the bunker picture. The grass around it uses the same fairway and rough
/// tiles as the ground, so a bunker in the fairway meets fairway grass and one in the rough meets rough.
enum BunkerSurface {
    private static var graph: ShaderGraphMaterial?

    static func material(
        picture: CGImage, paint: CGImage, direction: CGImage, bounds: CGRect,
        bunkerColor: CGImage, bunkerNormal: CGImage
    ) async throws -> any Material {
        let painted = try await TextureResource(image: picture, options: .init(semantic: .color))
        do {
            try await loadGraph()
            let maps = try await GroundMaterial.grassTextures()
            let detail = try await GroundMaterial.bladeTexture()
            let paintMap = try await TextureResource(image: paint, options: .init(semantic: .raw))
            let stripes = try await TextureResource(image: direction, options: .init(semantic: .raw))
            let sand = try await TextureResource(image: bunkerColor, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
            let sandNormal = try await TextureResource(image: bunkerNormal, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll))
            guard let maskImage = grassMask(from: bunkerColor) else { throw CocoaError(.fileReadCorruptFile) }
            let mask = try await TextureResource(image: maskImage, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll))
            if var material = graph {
                try material.setParameter(name: "picture", value: .textureResource(painted))
                try material.setParameter(name: "detail", value: .textureResource(detail))
                try material.setParameter(name: "paint", value: .textureResource(paintMap))
                try material.setParameter(name: "direction", value: .textureResource(stripes))
                try material.setParameter(name: "roughColor", value: .textureResource(maps.roughColor))
                try material.setParameter(name: "roughNormal", value: .textureResource(maps.roughNormal))
                try material.setParameter(name: "fairwayColor", value: .textureResource(maps.fairwayColor))
                try material.setParameter(name: "fairwayNormal", value: .textureResource(maps.fairwayNormal))
                try material.setParameter(name: "bunkerColor", value: .textureResource(sand))
                try material.setParameter(name: "bunkerNormal", value: .textureResource(sandNormal))
                try material.setParameter(name: "grassMask", value: .textureResource(mask))
                try material.setParameter(name: "repeats", value: .simd2Float(
                    SIMD2(Float(bounds.width), Float(bounds.height)) / GroundMaterial.detailMeters
                ))
                try material.setParameter(name: "boundsMin", value: .simd2Float(
                    SIMD2(Float(bounds.minX), Float(bounds.minY))
                ))
                try material.setParameter(name: "boundsSize", value: .simd2Float(
                    SIMD2(Float(bounds.width), Float(bounds.height))
                ))
                try material.setParameter(name: "stripeStrength", value: .float(GroundMaterial.stripeStrength))
                return material
            }
        } catch {
            return try await plain(color: bunkerColor)
        }
        return try await plain(color: bunkerColor)
    }

    static func plain(color: CGImage) async throws -> any Material {
        var material = PhysicallyBasedMaterial()
        let texture = try await TextureResource(image: color, options: .init(semantic: .color))
        material.baseColor = .init(tint: .white, texture: .init(texture))
        material.roughness = 0.9
        return material
    }

    /// White where the bunker picture is grass, black where it is sand. The shader uses this
    /// so the collar can take the surrounding ground without depending on sampled color space.
    static func grassMask(from image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Float(pixels[index])
            let green = Float(pixels[index + 1])
            let lead = (green - red) / 255
            let edge = min(1, max(0, (lead - 0.02) / 0.06))
            let value = UInt8(edge * edge * (3 - 2 * edge) * 255)
            pixels[index] = value
            pixels[index + 1] = value
            pixels[index + 2] = value
            pixels[index + 3] = 255
        }
        return pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return context.makeImage()
        }
    }

    private static func loadGraph() async throws {
        if graph == nil {
            graph = try await ShaderGraphMaterial(named: "/Root/Bunker", from: Data(source.utf8))
        }
    }

    private static let source = """
    #usda 1.0
    (
        defaultPrim = "Root"
        metersPerUnit = 1
        upAxis = "Y"
    )

    def Xform "Root"
    {
        def Material "Bunker"
        {
            asset inputs:picture ( colorSpace = "srgb_texture" )
            asset inputs:detail ( colorSpace = "raw" )
            asset inputs:paint ( colorSpace = "raw" )
            asset inputs:direction ( colorSpace = "raw" )
            asset inputs:roughColor ( colorSpace = "srgb_texture" )
            asset inputs:roughNormal ( colorSpace = "raw" )
            asset inputs:fairwayColor ( colorSpace = "srgb_texture" )
            asset inputs:fairwayNormal ( colorSpace = "raw" )
            asset inputs:bunkerColor ( colorSpace = "srgb_texture" )
            asset inputs:bunkerNormal ( colorSpace = "raw" )
            asset inputs:grassMask ( colorSpace = "raw" )
            float2 inputs:repeats = (100, 100)
            float2 inputs:boundsMin = (0, 0)
            float2 inputs:boundsSize = (100, 100)
            float inputs:stripeStrength = 0.06
            float inputs:debugPaint = 0
            token outputs:mtlx:surface.connect = </Root/Bunker/Surface.outputs:out>

            def Shader "Coordinates"
            {
                uniform token info:id = "ND_texcoord_vector2"
                float2 outputs:out
            }
            def Shader "WorldPosition"
            {
                uniform token info:id = "ND_position_vector3"
                string inputs:space = "world"
                float3 outputs:out
            }
            def Shader "WorldParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                float3 inputs:in.connect = </Root/Bunker/WorldPosition.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "WorldXZ"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Bunker/WorldParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/WorldParts.outputs:outz>
                float2 outputs:out
            }
            def Shader "HoleShift"
            {
                uniform token info:id = "ND_subtract_vector2"
                float2 inputs:in1.connect = </Root/Bunker/WorldXZ.outputs:out>
                float2 inputs:in2.connect = </Root/Bunker.inputs:boundsMin>
                float2 outputs:out
            }
            def Shader "HoleShiftParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Bunker/HoleShift.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "BoundsParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Bunker.inputs:boundsSize>
                float outputs:outx
                float outputs:outy
            }
            def Shader "HoleU"
            {
                uniform token info:id = "ND_divide_float"
                float inputs:in1.connect = </Root/Bunker/HoleShiftParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/BoundsParts.outputs:outx>
                float outputs:out
            }
            def Shader "HoleV"
            {
                uniform token info:id = "ND_divide_float"
                float inputs:in1.connect = </Root/Bunker/HoleShiftParts.outputs:outy>
                float inputs:in2.connect = </Root/Bunker/BoundsParts.outputs:outy>
                float outputs:out
            }
            def Shader "HoleUV"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Bunker/HoleU.outputs:out>
                float inputs:in2.connect = </Root/Bunker/HoleV.outputs:out>
                float2 outputs:out
            }
            def Shader "Repeat"
            {
                uniform token info:id = "ND_multiply_vector2"
                float2 inputs:in1.connect = </Root/Bunker/HoleUV.outputs:out>
                float2 inputs:in2.connect = </Root/Bunker.inputs:repeats>
                float2 outputs:out
            }
            def Shader "Picture"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:picture>
                float2 inputs:texcoord.connect = </Root/Bunker/HoleUV.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }
            def Shader "Detail"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:detail>
                float2 inputs:texcoord.connect = </Root/Bunker/Repeat.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }
            def Shader "Blend"
            {
                uniform token info:id = "ND_multiply_color3"
                color3f inputs:in1.connect = </Root/Bunker/Picture.outputs:out>
                color3f inputs:in2.connect = </Root/Bunker/Detail.outputs:out>
                color3f outputs:out
            }
            def Shader "Double"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Bunker/Blend.outputs:out>
                float inputs:in2 = 2
                color3f outputs:out
            }

            def Shader "Paint"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color4"
                asset inputs:file.connect = </Root/Bunker.inputs:paint>
                float2 inputs:texcoord.connect = </Root/Bunker/HoleUV.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color4f outputs:out
            }
            def Shader "FairwayW"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Bunker/Paint.outputs:out>
                int inputs:index = 0
                float outputs:out
            }
            def Shader "FirstW"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Bunker/Paint.outputs:out>
                int inputs:index = 1
                float outputs:out
            }
            def Shader "PaintedW"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Bunker/Paint.outputs:out>
                int inputs:index = 2
                float outputs:out
            }
            def Shader "StripeFade"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Bunker/Paint.outputs:out>
                int inputs:index = 3
                float outputs:out
            }

            def Shader "World"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Bunker/WorldParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/WorldParts.outputs:outz>
                float2 outputs:out
            }
            def Shader "BlockCoord"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Bunker/World.outputs:out>
                float inputs:in2 = 32
                float2 outputs:out
            }
            def Shader "Block"
            {
                uniform token info:id = "ND_floor_vector2"
                float2 inputs:in.connect = </Root/Bunker/BlockCoord.outputs:out>
                float2 outputs:out
            }
            def Shader "HashDot"
            {
                uniform token info:id = "ND_dotproduct_vector2"
                float2 inputs:in1.connect = </Root/Bunker/Block.outputs:out>
                float2 inputs:in2 = (12.9898, 78.233)
                float outputs:out
            }
            def Shader "HashSin"
            {
                uniform token info:id = "ND_sin_float"
                float inputs:in.connect = </Root/Bunker/HashDot.outputs:out>
                float outputs:out
            }
            def Shader "HashScale"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/HashSin.outputs:out>
                float inputs:in2 = 43758.5453
                float outputs:out
            }
            def Shader "HashFloor"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Bunker/HashScale.outputs:out>
                float outputs:out
            }
            def Shader "Hash"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Bunker/HashScale.outputs:out>
                float inputs:in2.connect = </Root/Bunker/HashFloor.outputs:out>
                float outputs:out
            }
            def Shader "TurnIndex"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/Hash.outputs:out>
                float inputs:in2 = 4
                float outputs:out
            }
            def Shader "TurnFloor"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Bunker/TurnIndex.outputs:out>
                float outputs:out
            }
            def Shader "Turn"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/TurnFloor.outputs:out>
                float inputs:in2 = 90
                float outputs:out
            }
            def Shader "BlockOrigin"
            {
                uniform token info:id = "ND_multiply_vector2FA"
                float2 inputs:in1.connect = </Root/Bunker/Block.outputs:out>
                float inputs:in2 = 32
                float2 outputs:out
            }
            def Shader "BlockCenter"
            {
                uniform token info:id = "ND_add_vector2"
                float2 inputs:in1.connect = </Root/Bunker/BlockOrigin.outputs:out>
                float2 inputs:in2 = (16, 16)
                float2 outputs:out
            }
            def Shader "FromCenter"
            {
                uniform token info:id = "ND_subtract_vector2"
                float2 inputs:in1.connect = </Root/Bunker/World.outputs:out>
                float2 inputs:in2.connect = </Root/Bunker/BlockCenter.outputs:out>
                float2 outputs:out
            }
            def Shader "Spun"
            {
                uniform token info:id = "ND_rotate2d_vector2"
                float2 inputs:in.connect = </Root/Bunker/FromCenter.outputs:out>
                float inputs:amount.connect = </Root/Bunker/Turn.outputs:out>
                float2 outputs:out
            }
            def Shader "SpunWorld"
            {
                uniform token info:id = "ND_add_vector2"
                float2 inputs:in1.connect = </Root/Bunker/Spun.outputs:out>
                float2 inputs:in2.connect = </Root/Bunker/BlockCenter.outputs:out>
                float2 outputs:out
            }
            def Shader "GrassUV"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Bunker/SpunWorld.outputs:out>
                float inputs:in2 = 4
                float2 outputs:out
            }

            def Shader "RoughColor"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:roughColor>
                float2 inputs:texcoord.connect = </Root/Bunker/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "FairwaySample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:fairwayColor>
                float2 inputs:texcoord.connect = </Root/Bunker/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "TintCoord"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Bunker/World.outputs:out>
                float inputs:in2 = 20
                float2 outputs:out
            }
            def Shader "TintParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Bunker/TintCoord.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "TintPosition"
            {
                uniform token info:id = "ND_combine3_vector3"
                float inputs:in1.connect = </Root/Bunker/TintParts.outputs:outx>
                float inputs:in2 = 0
                float inputs:in3.connect = </Root/Bunker/TintParts.outputs:outy>
                float3 outputs:out
            }
            def Shader "TintNoise"
            {
                uniform token info:id = "ND_noise3d_float"
                float inputs:amplitude = 1
                float inputs:pivot = 0
                float3 inputs:position.connect = </Root/Bunker/TintPosition.outputs:out>
                float outputs:out
            }
            def Shader "TintSwing"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/TintNoise.outputs:out>
                float inputs:in2 = 0.08
                float outputs:out
            }
            def Shader "Tint"
            {
                uniform token info:id = "ND_add_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Bunker/TintSwing.outputs:out>
                float outputs:out
            }
            def Shader "RoughTinted"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Bunker/RoughColor.outputs:out>
                float inputs:in2.connect = </Root/Bunker/Tint.outputs:out>
                color3f outputs:out
            }

            def Shader "DirectionSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:direction>
                float2 inputs:texcoord.connect = </Root/Bunker/HoleUV.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color3f outputs:out
            }
            def Shader "DirX"
            {
                uniform token info:id = "ND_extract_color3"
                color3f inputs:in.connect = </Root/Bunker/DirectionSample.outputs:out>
                int inputs:index = 0
                float outputs:out
            }
            def Shader "DirZ"
            {
                uniform token info:id = "ND_extract_color3"
                color3f inputs:in.connect = </Root/Bunker/DirectionSample.outputs:out>
                int inputs:index = 1
                float outputs:out
            }
            def Shader "DirX2"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/DirX.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "DirZ2"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/DirZ.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "DirXN"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Bunker/DirX2.outputs:out>
                float inputs:in2 = 1
                float outputs:out
            }
            def Shader "DirZN"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Bunker/DirZ2.outputs:out>
                float inputs:in2 = 1
                float outputs:out
            }
            def Shader "DirZNeg"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/DirZN.outputs:out>
                float inputs:in2 = -1
                float outputs:out
            }
            def Shader "StripeAcross"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Bunker/DirZNeg.outputs:out>
                float inputs:in2.connect = </Root/Bunker/DirXN.outputs:out>
                float2 outputs:out
            }
            def Shader "StripeCoord"
            {
                uniform token info:id = "ND_dotproduct_vector2"
                float2 inputs:in1.connect = </Root/Bunker/World.outputs:out>
                float2 inputs:in2.connect = </Root/Bunker/StripeAcross.outputs:out>
                float outputs:out
            }
            def Shader "StripePhase"
            {
                uniform token info:id = "ND_divide_float"
                float inputs:in1.connect = </Root/Bunker/StripeCoord.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "StripeBand"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Bunker/StripePhase.outputs:out>
                float outputs:out
            }
            def Shader "StripeLocal"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Bunker/StripePhase.outputs:out>
                float inputs:in2.connect = </Root/Bunker/StripeBand.outputs:out>
                float outputs:out
            }
            def Shader "StripeToEnd"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Bunker/StripeLocal.outputs:out>
                float outputs:out
            }
            def Shader "StripeEdge"
            {
                uniform token info:id = "ND_min_float"
                float inputs:in1.connect = </Root/Bunker/StripeLocal.outputs:out>
                float inputs:in2.connect = </Root/Bunker/StripeToEnd.outputs:out>
                float outputs:out
            }
            def Shader "StripeEdgeM"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/StripeEdge.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "StripeSoft"
            {
                uniform token info:id = "ND_smoothstep_float"
                float inputs:in.connect = </Root/Bunker/StripeEdgeM.outputs:out>
                float inputs:low = 0
                float inputs:high = 0.15
                float outputs:out
            }
            def Shader "BandHalf"
            {
                uniform token info:id = "ND_divide_float"
                float inputs:in1.connect = </Root/Bunker/StripeBand.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "BandHalfFloor"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Bunker/BandHalf.outputs:out>
                float outputs:out
            }
            def Shader "BandEven"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/BandHalfFloor.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "BandParity"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Bunker/StripeBand.outputs:out>
                float inputs:in2.connect = </Root/Bunker/BandEven.outputs:out>
                float outputs:out
            }
            def Shader "BandSignRaw"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/BandParity.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "BandSign"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Bunker/BandSignRaw.outputs:out>
                float outputs:out
            }
            def Shader "StripeSwing"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/BandSign.outputs:out>
                float inputs:in2.connect = </Root/Bunker.inputs:stripeStrength>
                float outputs:out
            }
            def Shader "StripeSoftSwing"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/StripeSwing.outputs:out>
                float inputs:in2.connect = </Root/Bunker/StripeSoft.outputs:out>
                float outputs:out
            }
            def Shader "StripeAmount"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Bunker/StripeSoftSwing.outputs:out>
                float inputs:in2.connect = </Root/Bunker/StripeFade.outputs:out>
                float outputs:out
            }
            def Shader "StripeMul"
            {
                uniform token info:id = "ND_add_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Bunker/StripeAmount.outputs:out>
                float outputs:out
            }
            def Shader "FairwayStriped"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Bunker/FairwaySample.outputs:out>
                float inputs:in2.connect = </Root/Bunker/StripeMul.outputs:out>
                color3f outputs:out
            }
            def Shader "GrassMix"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Bunker/FairwayStriped.outputs:out>
                color3f inputs:bg.connect = </Root/Bunker/RoughTinted.outputs:out>
                float inputs:mix.connect = </Root/Bunker/FairwayW.outputs:out>
                color3f outputs:out
            }
            def Shader "HalfSum"
            {
                uniform token info:id = "ND_add_color3"
                color3f inputs:in1.connect = </Root/Bunker/FairwaySample.outputs:out>
                color3f inputs:in2.connect = </Root/Bunker/RoughTinted.outputs:out>
                color3f outputs:out
            }
            def Shader "HalfCut"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Bunker/HalfSum.outputs:out>
                float inputs:in2 = 0.5
                color3f outputs:out
            }
            def Shader "GrassColor"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Bunker/HalfCut.outputs:out>
                color3f inputs:bg.connect = </Root/Bunker/GrassMix.outputs:out>
                float inputs:mix.connect = </Root/Bunker/FirstW.outputs:out>
                color3f outputs:out
            }
            def Shader "SurfaceColor"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Bunker/PaintedW.outputs:out>
                float inputs:value2 = 0.5
                color3f inputs:in1.connect = </Root/Bunker/Double.outputs:out>
                color3f inputs:in2.connect = </Root/Bunker/GrassColor.outputs:out>
                color3f outputs:out
            }

            def Shader "DebugFair"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Bunker/FairwayW.outputs:out>
                float inputs:value2 = 0.5
                color3f inputs:in1 = (0.85, 0.12, 0.10)
                color3f inputs:in2 = (0.45, 0.45, 0.45)
                color3f outputs:out
            }
            def Shader "DebugCut"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Bunker/FirstW.outputs:out>
                float inputs:value2 = 0.5
                color3f inputs:in1 = (0.95, 0.55, 0.12)
                color3f inputs:in2.connect = </Root/Bunker/DebugFair.outputs:out>
                color3f outputs:out
            }
            def Shader "Color"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Bunker.inputs:debugPaint>
                float inputs:value2 = 0.5
                color3f inputs:in1.connect = </Root/Bunker/DebugCut.outputs:out>
                color3f inputs:in2.connect = </Root/Bunker/SurfaceColor.outputs:out>
                color3f outputs:out
            }

            def Shader "RoughNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:roughNormal>
                float2 inputs:texcoord.connect = </Root/Bunker/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "FairNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:fairwayNormal>
                float2 inputs:texcoord.connect = </Root/Bunker/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "RoughNormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Bunker/RoughNormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "FairNormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Bunker/FairNormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "RoughDecoded"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Bunker/RoughNormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "FairDecoded"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Bunker/FairNormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "RoughParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                float3 inputs:in.connect = </Root/Bunker/RoughDecoded.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "FairParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                float3 inputs:in.connect = </Root/Bunker/FairDecoded.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "RoughXY"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Bunker/RoughParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/RoughParts.outputs:outy>
                float2 outputs:out
            }
            def Shader "FairXY"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Bunker/FairParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/FairParts.outputs:outy>
                float2 outputs:out
            }
            def Shader "RoughSpun"
            {
                uniform token info:id = "ND_rotate2d_vector2"
                float2 inputs:in.connect = </Root/Bunker/RoughXY.outputs:out>
                float inputs:amount.connect = </Root/Bunker/Turn.outputs:out>
                float2 outputs:out
            }
            def Shader "FairSpun"
            {
                uniform token info:id = "ND_rotate2d_vector2"
                float2 inputs:in.connect = </Root/Bunker/FairXY.outputs:out>
                float inputs:amount.connect = </Root/Bunker/Turn.outputs:out>
                float2 outputs:out
            }
            def Shader "RoughSpunParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Bunker/RoughSpun.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "FairSpunParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Bunker/FairSpun.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "RoughTurned"
            {
                uniform token info:id = "ND_combine3_vector3"
                float inputs:in1.connect = </Root/Bunker/RoughSpunParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/RoughSpunParts.outputs:outy>
                float inputs:in3.connect = </Root/Bunker/RoughParts.outputs:outz>
                float3 outputs:out
            }
            def Shader "FairTurned"
            {
                uniform token info:id = "ND_combine3_vector3"
                float inputs:in1.connect = </Root/Bunker/FairSpunParts.outputs:outx>
                float inputs:in2.connect = </Root/Bunker/FairSpunParts.outputs:outy>
                float inputs:in3.connect = </Root/Bunker/FairParts.outputs:outz>
                float3 outputs:out
            }
            def Shader "NormalMix"
            {
                uniform token info:id = "ND_mix_vector3"
                float3 inputs:fg.connect = </Root/Bunker/FairTurned.outputs:out>
                float3 inputs:bg.connect = </Root/Bunker/RoughTurned.outputs:out>
                float inputs:mix.connect = </Root/Bunker/FairwayW.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalHalfSum"
            {
                uniform token info:id = "ND_add_vector3"
                float3 inputs:in1.connect = </Root/Bunker/FairTurned.outputs:out>
                float3 inputs:in2.connect = </Root/Bunker/RoughTurned.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalHalf"
            {
                uniform token info:id = "ND_multiply_vector3FA"
                float3 inputs:in1.connect = </Root/Bunker/NormalHalfSum.outputs:out>
                float inputs:in2 = 0.5
                float3 outputs:out
            }
            def Shader "NormalCut"
            {
                uniform token info:id = "ND_mix_vector3"
                float3 inputs:fg.connect = </Root/Bunker/NormalHalf.outputs:out>
                float3 inputs:bg.connect = </Root/Bunker/NormalMix.outputs:out>
                float inputs:mix.connect = </Root/Bunker/FirstW.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalGrass"
            {
                uniform token info:id = "ND_normalize_vector3"
                float3 inputs:in.connect = </Root/Bunker/NormalCut.outputs:out>
                float3 outputs:out
            }
            def Shader "Normal"
            {
                uniform token info:id = "ND_ifgreater_vector3"
                float inputs:value1.connect = </Root/Bunker/PaintedW.outputs:out>
                float inputs:value2 = 0.5
                float3 inputs:in1 = (0, 0, 1)
                float3 inputs:in2.connect = </Root/Bunker/NormalGrass.outputs:out>
                float3 outputs:out
            }
            def Shader "RoughnessGrass"
            {
                uniform token info:id = "ND_mix_float"
                float inputs:fg = 0.85
                float inputs:bg = 0.92
                float inputs:mix.connect = </Root/Bunker/FairwayW.outputs:out>
                float outputs:out
            }
            def Shader "RoughnessCut"
            {
                uniform token info:id = "ND_mix_float"
                float inputs:fg = 0.885
                float inputs:bg.connect = </Root/Bunker/RoughnessGrass.outputs:out>
                float inputs:mix.connect = </Root/Bunker/FirstW.outputs:out>
                float outputs:out
            }
            def Shader "Roughness"
            {
                uniform token info:id = "ND_ifgreater_float"
                float inputs:value1.connect = </Root/Bunker/PaintedW.outputs:out>
                float inputs:value2 = 0.5
                float inputs:in1 = 0.9
                float inputs:in2.connect = </Root/Bunker/RoughnessCut.outputs:out>
                float outputs:out
            }

            def Shader "BunkerSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:bunkerColor>
                float2 inputs:texcoord.connect = </Root/Bunker/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }
            def Shader "GrassMaskSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:grassMask>
                float2 inputs:texcoord.connect = </Root/Bunker/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }
            def Shader "GrassMask"
            {
                uniform token info:id = "ND_extract_color3"
                color3f inputs:in.connect = </Root/Bunker/GrassMaskSample.outputs:out>
                int inputs:index = 0
                float outputs:out
            }
            def Shader "BlendedColor"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Bunker/SurfaceColor.outputs:out>
                color3f inputs:bg.connect = </Root/Bunker/BunkerSample.outputs:out>
                float inputs:mix.connect = </Root/Bunker/GrassMask.outputs:out>
                color3f outputs:out
            }
            def Shader "BunkerNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Bunker.inputs:bunkerNormal>
                float2 inputs:texcoord.connect = </Root/Bunker/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }
            def Shader "BunkerNormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Bunker/BunkerNormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "BunkerNormalDecoded"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Bunker/BunkerNormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "BlendedNormal"
            {
                uniform token info:id = "ND_mix_vector3"
                float3 inputs:fg.connect = </Root/Bunker/Normal.outputs:out>
                float3 inputs:bg.connect = </Root/Bunker/BunkerNormalDecoded.outputs:out>
                float inputs:mix.connect = </Root/Bunker/GrassMask.outputs:out>
                float3 outputs:out
            }
            def Shader "BlendedNormalUnit"
            {
                uniform token info:id = "ND_normalize_vector3"
                float3 inputs:in.connect = </Root/Bunker/BlendedNormal.outputs:out>
                float3 outputs:out
            }
            def Shader "BlendedRoughness"
            {
                uniform token info:id = "ND_mix_float"
                float inputs:fg.connect = </Root/Bunker/Roughness.outputs:out>
                float inputs:bg = 0.92
                float inputs:mix.connect = </Root/Bunker/GrassMask.outputs:out>
                float outputs:out
            }
            def Shader "Surface"
            {
                uniform token info:id = "ND_realitykit_pbr_surfaceshader"
                color3f inputs:baseColor.connect = </Root/Bunker/BlendedColor.outputs:out>
                float3 inputs:normal.connect = </Root/Bunker/BlendedNormalUnit.outputs:out>
                float inputs:roughness.connect = </Root/Bunker/BlendedRoughness.outputs:out>
                float inputs:metallic = 0
                float inputs:specular = 0.2
                token outputs:out
            }
        }
    }

    """
}
