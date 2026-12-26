import CoreGraphics
import Foundation
import Metal
import RealityKit
import UIKit
import simd

/// The hole's ground. Fairway and tee use the fairway photo, rough uses the rough photo,
/// the collar between them is half of each, and the green uses the green photo.
/// Bunkers and water keep the painted picture.
enum GroundMaterial {
    /// Meters covered by one repeat of the blades.
    static let detailMeters: Float = 3
    /// Meters covered by one repeat of the grass photos.
    static let tileMeters: Float = 4
    /// Grass UVs turn by a quarter turn inside each block of this size.
    static let blockMeters: Float = 32
    static let tintAmount: Float = 0.08
    static let tintMeters: Float = 20
    /// Default swing of the mowing stripes, so a band is 6% brighter or darker.
    static let stripeStrength: Float = 0.06

    private static var graph: ShaderGraphMaterial?
    private static var detail: TextureResource?
    private static var roughColor: TextureResource?
    private static var roughNormal: TextureResource?
    private static var fairwayColor: TextureResource?
    private static var fairwayNormal: TextureResource?
    private static var greenColor: TextureResource?
    private static var greenNormal: TextureResource?

    static func make(
        picture: CGImage, paint: CGImage, direction: CGImage, bounds: CGRect,
        greenMask: CGImage? = nil, debugPaint: Bool = false
    ) async throws -> any Material {
        let texture = try await TextureResource(image: picture, options: .init(semantic: .color))
        do {
            try await loadGraph()
            let painted = try await TextureResource(image: paint, options: .init(semantic: .raw))
            let stripes = try await TextureResource(image: direction, options: .init(semantic: .raw))
            let mask = try await TextureResource(
                image: greenMask ?? paint, options: .init(semantic: .raw)
            )
            if var material = graph, let detail, let roughColor, let roughNormal, let fairwayColor, let fairwayNormal,
               let greenColor, let greenNormal {
                try material.setParameter(name: "picture", value: .textureResource(texture))
                try material.setParameter(name: "detail", value: .textureResource(detail))
                try material.setParameter(name: "paint", value: .textureResource(painted))
                try material.setParameter(name: "direction", value: .textureResource(stripes))
                try material.setParameter(name: "roughColor", value: .textureResource(roughColor))
                try material.setParameter(name: "roughNormal", value: .textureResource(roughNormal))
                try material.setParameter(name: "fairwayColor", value: .textureResource(fairwayColor))
                try material.setParameter(name: "fairwayNormal", value: .textureResource(fairwayNormal))
                try material.setParameter(name: "greenColor", value: .textureResource(greenColor))
                try material.setParameter(name: "greenNormal", value: .textureResource(greenNormal))
                try material.setParameter(name: "greenMask", value: .textureResource(mask))
                try material.setParameter(name: "greenOn", value: .float(greenMask == nil ? 0 : 1))
                try material.setParameter(name: "repeats", value: .simd2Float(
                    SIMD2(Float(bounds.width), Float(bounds.height)) / detailMeters
                ))
                try material.setParameter(name: "boundsMin", value: .simd2Float(
                    SIMD2(Float(bounds.minX), Float(bounds.minY))
                ))
                try material.setParameter(name: "boundsSize", value: .simd2Float(
                    SIMD2(Float(bounds.width), Float(bounds.height))
                ))
                try material.setParameter(name: "stripeStrength", value: .float(stripeStrength))
                try material.setParameter(name: "debugPaint", value: .float(debugPaint ? 1 : 0))
                return material
            }
        } catch {
            print("Ground detail unavailable: \(error)")
        }
        return plain(texture)
    }

    private static func loadGraph() async throws {
        if graph == nil {
            graph = try await ShaderGraphMaterial(named: "/Root/Ground", from: Data(source.utf8))
        }
        if detail == nil {
            let tile = try await Task.detached { try GroundPainter.bladeTile() }.value
            if let image = CGImage.rgba(tile.pixels, width: tile.width, height: tile.height) {
                detail = try await TextureResource(image: image, options: .init(semantic: .raw))
            }
        }
        if roughColor == nil { roughColor = try await texture(tile: "rough_tile_1", image: 0, semantic: .color) }
        if roughNormal == nil { roughNormal = try await texture(tile: "rough_tile_1", image: 1, semantic: .raw) }
        if fairwayColor == nil { fairwayColor = try await texture(tile: "fairway_tile_1", image: 0, semantic: .color) }
        if fairwayNormal == nil { fairwayNormal = try await texture(tile: "fairway_tile_1", image: 1, semantic: .raw) }
        if greenColor == nil { greenColor = try await texture(tile: "green_tile", image: 0, semantic: .color) }
        if greenNormal == nil { greenNormal = try await texture(tile: "green_tile", image: 1, semantic: .raw) }
    }

    static func bladeTexture() async throws -> TextureResource {
        try await loadGraph()
        guard let detail else { throw CocoaError(.fileNoSuchFile) }
        return detail
    }

    /// Grass pictures already loaded for the ground, so a bunker collar can use the same tiles.
    static func grassTextures() async throws -> (
        roughColor: TextureResource, roughNormal: TextureResource,
        fairwayColor: TextureResource, fairwayNormal: TextureResource
    ) {
        try await loadGraph()
        guard let roughColor, let roughNormal, let fairwayColor, let fairwayNormal else {
            throw CocoaError(.fileNoSuchFile)
        }
        return (roughColor, roughNormal, fairwayColor, fairwayNormal)
    }

    private static func texture(tile: String, image: Int, semantic: TextureResource.Semantic) async throws -> TextureResource {
        let picture = try GLBAsset.image(tile, index: image)
        return try await TextureResource(
            image: picture,
            options: .init(semantic: semantic, mipmapsMode: .allocateAndGenerateAll)
        )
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
        material.textureCoordinateTransform = .init(offset: SIMD2(0, 1), scale: SIMD2(1, -1))
        material.roughness = 0.9
        material.metallic = 0.0
        material.specular = 0.2
        return material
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
        def Material "Ground"
        {
            asset inputs:picture ( colorSpace = "srgb_texture" )
            asset inputs:detail ( colorSpace = "raw" )
            asset inputs:paint ( colorSpace = "raw" )
            asset inputs:direction ( colorSpace = "raw" )
            asset inputs:roughColor ( colorSpace = "srgb_texture" )
            asset inputs:roughNormal ( colorSpace = "raw" )
            asset inputs:fairwayColor ( colorSpace = "srgb_texture" )
            asset inputs:fairwayNormal ( colorSpace = "raw" )
            asset inputs:greenColor ( colorSpace = "srgb_texture" )
            asset inputs:greenNormal ( colorSpace = "raw" )
            asset inputs:greenMask ( colorSpace = "raw" )
            float inputs:greenOn = 0
            float2 inputs:repeats = (100, 100)
            float2 inputs:boundsMin = (0, 0)
            float2 inputs:boundsSize = (100, 100)
            float inputs:stripeStrength = 0.06
            float inputs:debugPaint = 0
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

            def Shader "Paint"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color4"
                asset inputs:file.connect = </Root/Ground.inputs:paint>
                float2 inputs:texcoord.connect = </Root/Ground/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color4f outputs:out
            }
            def Shader "FairwayW"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Ground/Paint.outputs:out>
                int inputs:index = 0
                float outputs:out
            }
            def Shader "FirstW"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Ground/Paint.outputs:out>
                int inputs:index = 1
                float outputs:out
            }
            def Shader "PaintedW"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Ground/Paint.outputs:out>
                int inputs:index = 2
                float outputs:out
            }
            def Shader "StripeFade"
            {
                uniform token info:id = "ND_extract_color4"
                color4f inputs:in.connect = </Root/Ground/Paint.outputs:out>
                int inputs:index = 3
                float outputs:out
            }

            def Shader "WorldOffset"
            {
                uniform token info:id = "ND_multiply_vector2"
                float2 inputs:in1.connect = </Root/Ground/Coordinates.outputs:out>
                float2 inputs:in2.connect = </Root/Ground.inputs:boundsSize>
                float2 outputs:out
            }
            def Shader "World"
            {
                uniform token info:id = "ND_add_vector2"
                float2 inputs:in1.connect = </Root/Ground/WorldOffset.outputs:out>
                float2 inputs:in2.connect = </Root/Ground.inputs:boundsMin>
                float2 outputs:out
            }
            def Shader "BlockCoord"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Ground/World.outputs:out>
                float inputs:in2 = 32
                float2 outputs:out
            }
            def Shader "Block"
            {
                uniform token info:id = "ND_floor_vector2"
                float2 inputs:in.connect = </Root/Ground/BlockCoord.outputs:out>
                float2 outputs:out
            }
            def Shader "HashDot"
            {
                uniform token info:id = "ND_dotproduct_vector2"
                float2 inputs:in1.connect = </Root/Ground/Block.outputs:out>
                float2 inputs:in2 = (12.9898, 78.233)
                float outputs:out
            }
            def Shader "HashSin"
            {
                uniform token info:id = "ND_sin_float"
                float inputs:in.connect = </Root/Ground/HashDot.outputs:out>
                float outputs:out
            }
            def Shader "HashScale"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/HashSin.outputs:out>
                float inputs:in2 = 43758.5453
                float outputs:out
            }
            def Shader "HashFloor"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Ground/HashScale.outputs:out>
                float outputs:out
            }
            def Shader "Hash"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Ground/HashScale.outputs:out>
                float inputs:in2.connect = </Root/Ground/HashFloor.outputs:out>
                float outputs:out
            }
            def Shader "TurnIndex"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/Hash.outputs:out>
                float inputs:in2 = 4
                float outputs:out
            }
            def Shader "TurnFloor"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Ground/TurnIndex.outputs:out>
                float outputs:out
            }
            def Shader "Turn"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/TurnFloor.outputs:out>
                float inputs:in2 = 90
                float outputs:out
            }
            def Shader "BlockOrigin"
            {
                uniform token info:id = "ND_multiply_vector2FA"
                float2 inputs:in1.connect = </Root/Ground/Block.outputs:out>
                float inputs:in2 = 32
                float2 outputs:out
            }
            def Shader "BlockCenter"
            {
                uniform token info:id = "ND_add_vector2"
                float2 inputs:in1.connect = </Root/Ground/BlockOrigin.outputs:out>
                float2 inputs:in2 = (16, 16)
                float2 outputs:out
            }
            def Shader "FromCenter"
            {
                uniform token info:id = "ND_subtract_vector2"
                float2 inputs:in1.connect = </Root/Ground/World.outputs:out>
                float2 inputs:in2.connect = </Root/Ground/BlockCenter.outputs:out>
                float2 outputs:out
            }
            def Shader "Spun"
            {
                uniform token info:id = "ND_rotate2d_vector2"
                float2 inputs:in.connect = </Root/Ground/FromCenter.outputs:out>
                float inputs:amount.connect = </Root/Ground/Turn.outputs:out>
                float2 outputs:out
            }
            def Shader "SpunWorld"
            {
                uniform token info:id = "ND_add_vector2"
                float2 inputs:in1.connect = </Root/Ground/Spun.outputs:out>
                float2 inputs:in2.connect = </Root/Ground/BlockCenter.outputs:out>
                float2 outputs:out
            }
            def Shader "GrassUV"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Ground/SpunWorld.outputs:out>
                float inputs:in2 = 4
                float2 outputs:out
            }

            def Shader "RoughColor"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:roughColor>
                float2 inputs:texcoord.connect = </Root/Ground/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "FairwaySample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:fairwayColor>
                float2 inputs:texcoord.connect = </Root/Ground/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "TintCoord"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Ground/World.outputs:out>
                float inputs:in2 = 20
                float2 outputs:out
            }
            def Shader "TintParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Ground/TintCoord.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "TintPosition"
            {
                uniform token info:id = "ND_combine3_vector3"
                float inputs:in1.connect = </Root/Ground/TintParts.outputs:outx>
                float inputs:in2 = 0
                float inputs:in3.connect = </Root/Ground/TintParts.outputs:outy>
                float3 outputs:out
            }
            def Shader "TintNoise"
            {
                uniform token info:id = "ND_noise3d_float"
                float inputs:amplitude = 1
                float inputs:pivot = 0
                float3 inputs:position.connect = </Root/Ground/TintPosition.outputs:out>
                float outputs:out
            }
            def Shader "TintSwing"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/TintNoise.outputs:out>
                float inputs:in2 = 0.08
                float outputs:out
            }
            def Shader "Tint"
            {
                uniform token info:id = "ND_add_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Ground/TintSwing.outputs:out>
                float outputs:out
            }
            def Shader "RoughTinted"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Ground/RoughColor.outputs:out>
                float inputs:in2.connect = </Root/Ground/Tint.outputs:out>
                color3f outputs:out
            }

            def Shader "DirectionSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:direction>
                float2 inputs:texcoord.connect = </Root/Ground/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color3f outputs:out
            }
            def Shader "DirX"
            {
                uniform token info:id = "ND_extract_color3"
                color3f inputs:in.connect = </Root/Ground/DirectionSample.outputs:out>
                int inputs:index = 0
                float outputs:out
            }
            def Shader "DirZ"
            {
                uniform token info:id = "ND_extract_color3"
                color3f inputs:in.connect = </Root/Ground/DirectionSample.outputs:out>
                int inputs:index = 1
                float outputs:out
            }
            def Shader "DirX2"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/DirX.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "DirZ2"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/DirZ.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "DirXN"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Ground/DirX2.outputs:out>
                float inputs:in2 = 1
                float outputs:out
            }
            def Shader "DirZN"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Ground/DirZ2.outputs:out>
                float inputs:in2 = 1
                float outputs:out
            }
            def Shader "DirZNeg"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/DirZN.outputs:out>
                float inputs:in2 = -1
                float outputs:out
            }
            def Shader "StripeAcross"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Ground/DirZNeg.outputs:out>
                float inputs:in2.connect = </Root/Ground/DirXN.outputs:out>
                float2 outputs:out
            }
            def Shader "StripeCoord"
            {
                uniform token info:id = "ND_dotproduct_vector2"
                float2 inputs:in1.connect = </Root/Ground/World.outputs:out>
                float2 inputs:in2.connect = </Root/Ground/StripeAcross.outputs:out>
                float outputs:out
            }
            def Shader "StripePhase"
            {
                uniform token info:id = "ND_divide_float"
                float inputs:in1.connect = </Root/Ground/StripeCoord.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "StripeBand"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Ground/StripePhase.outputs:out>
                float outputs:out
            }
            def Shader "StripeLocal"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Ground/StripePhase.outputs:out>
                float inputs:in2.connect = </Root/Ground/StripeBand.outputs:out>
                float outputs:out
            }
            def Shader "StripeToEnd"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Ground/StripeLocal.outputs:out>
                float outputs:out
            }
            def Shader "StripeEdge"
            {
                uniform token info:id = "ND_min_float"
                float inputs:in1.connect = </Root/Ground/StripeLocal.outputs:out>
                float inputs:in2.connect = </Root/Ground/StripeToEnd.outputs:out>
                float outputs:out
            }
            def Shader "StripeEdgeM"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/StripeEdge.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "StripeSoft"
            {
                uniform token info:id = "ND_smoothstep_float"
                float inputs:in.connect = </Root/Ground/StripeEdgeM.outputs:out>
                float inputs:low = 0
                float inputs:high = 0.15
                float outputs:out
            }
            def Shader "BandHalf"
            {
                uniform token info:id = "ND_divide_float"
                float inputs:in1.connect = </Root/Ground/StripeBand.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "BandHalfFloor"
            {
                uniform token info:id = "ND_floor_float"
                float inputs:in.connect = </Root/Ground/BandHalf.outputs:out>
                float outputs:out
            }
            def Shader "BandEven"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/BandHalfFloor.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "BandParity"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1.connect = </Root/Ground/StripeBand.outputs:out>
                float inputs:in2.connect = </Root/Ground/BandEven.outputs:out>
                float outputs:out
            }
            def Shader "BandSignRaw"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/BandParity.outputs:out>
                float inputs:in2 = 2
                float outputs:out
            }
            def Shader "BandSign"
            {
                uniform token info:id = "ND_subtract_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Ground/BandSignRaw.outputs:out>
                float outputs:out
            }
            def Shader "StripeSwing"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/BandSign.outputs:out>
                float inputs:in2.connect = </Root/Ground.inputs:stripeStrength>
                float outputs:out
            }
            def Shader "StripeSoftSwing"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/StripeSwing.outputs:out>
                float inputs:in2.connect = </Root/Ground/StripeSoft.outputs:out>
                float outputs:out
            }
            def Shader "StripeAmount"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/StripeSoftSwing.outputs:out>
                float inputs:in2.connect = </Root/Ground/StripeFade.outputs:out>
                float outputs:out
            }
            def Shader "StripeMul"
            {
                uniform token info:id = "ND_add_float"
                float inputs:in1 = 1
                float inputs:in2.connect = </Root/Ground/StripeAmount.outputs:out>
                float outputs:out
            }
            def Shader "FairwayStriped"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Ground/FairwaySample.outputs:out>
                float inputs:in2.connect = </Root/Ground/StripeMul.outputs:out>
                color3f outputs:out
            }
            def Shader "GrassMix"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Ground/FairwayStriped.outputs:out>
                color3f inputs:bg.connect = </Root/Ground/RoughTinted.outputs:out>
                float inputs:mix.connect = </Root/Ground/FairwayW.outputs:out>
                color3f outputs:out
            }
            def Shader "HalfSum"
            {
                uniform token info:id = "ND_add_color3"
                color3f inputs:in1.connect = </Root/Ground/FairwaySample.outputs:out>
                color3f inputs:in2.connect = </Root/Ground/RoughTinted.outputs:out>
                color3f outputs:out
            }
            def Shader "HalfCut"
            {
                uniform token info:id = "ND_multiply_color3FA"
                color3f inputs:in1.connect = </Root/Ground/HalfSum.outputs:out>
                float inputs:in2 = 0.5
                color3f outputs:out
            }
            def Shader "GrassColor"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Ground/HalfCut.outputs:out>
                color3f inputs:bg.connect = </Root/Ground/GrassMix.outputs:out>
                float inputs:mix.connect = </Root/Ground/FirstW.outputs:out>
                color3f outputs:out
            }
            def Shader "SurfaceColor"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Ground/PaintedW.outputs:out>
                float inputs:value2 = 0.5
                color3f inputs:in1.connect = </Root/Ground/Double.outputs:out>
                color3f inputs:in2.connect = </Root/Ground/GrassColor.outputs:out>
                color3f outputs:out
            }
            def Shader "GreenMaskSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:greenMask>
                float2 inputs:texcoord.connect = </Root/Ground/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color3f outputs:out
            }
            def Shader "GreenMaskParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                color3f inputs:in.connect = </Root/Ground/GreenMaskSample.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "GreenWeight"
            {
                uniform token info:id = "ND_multiply_float"
                float inputs:in1.connect = </Root/Ground/GreenMaskParts.outputs:outx>
                float inputs:in2.connect = </Root/Ground.inputs:greenOn>
                float outputs:out
            }
            def Shader "GreenSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:greenColor>
                float2 inputs:texcoord.connect = </Root/Ground/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "GreenOrSurface"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Ground/GreenSample.outputs:out>
                color3f inputs:bg.connect = </Root/Ground/SurfaceColor.outputs:out>
                float inputs:mix.connect = </Root/Ground/GreenWeight.outputs:out>
                color3f outputs:out
            }

            def Shader "DebugFair"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Ground/FairwayW.outputs:out>
                float inputs:value2 = 0.5
                color3f inputs:in1 = (0.85, 0.12, 0.10)
                color3f inputs:in2 = (0.45, 0.45, 0.45)
                color3f outputs:out
            }
            def Shader "DebugCut"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Ground/FirstW.outputs:out>
                float inputs:value2 = 0.5
                color3f inputs:in1 = (0.95, 0.55, 0.12)
                color3f inputs:in2.connect = </Root/Ground/DebugFair.outputs:out>
                color3f outputs:out
            }
            def Shader "Color"
            {
                uniform token info:id = "ND_ifgreater_color3"
                float inputs:value1.connect = </Root/Ground.inputs:debugPaint>
                float inputs:value2 = 0.5
                color3f inputs:in1.connect = </Root/Ground/DebugCut.outputs:out>
                color3f inputs:in2.connect = </Root/Ground/GreenOrSurface.outputs:out>
                color3f outputs:out
            }

            def Shader "RoughNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:roughNormal>
                float2 inputs:texcoord.connect = </Root/Ground/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "FairNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:fairwayNormal>
                float2 inputs:texcoord.connect = </Root/Ground/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "RoughNormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Ground/RoughNormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "FairNormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Ground/FairNormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "RoughDecoded"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Ground/RoughNormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "FairDecoded"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Ground/FairNormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "RoughParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                float3 inputs:in.connect = </Root/Ground/RoughDecoded.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "FairParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                float3 inputs:in.connect = </Root/Ground/FairDecoded.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "RoughXY"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Ground/RoughParts.outputs:outx>
                float inputs:in2.connect = </Root/Ground/RoughParts.outputs:outy>
                float2 outputs:out
            }
            def Shader "FairXY"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Ground/FairParts.outputs:outx>
                float inputs:in2.connect = </Root/Ground/FairParts.outputs:outy>
                float2 outputs:out
            }
            def Shader "RoughSpun"
            {
                uniform token info:id = "ND_rotate2d_vector2"
                float2 inputs:in.connect = </Root/Ground/RoughXY.outputs:out>
                float inputs:amount.connect = </Root/Ground/Turn.outputs:out>
                float2 outputs:out
            }
            def Shader "FairSpun"
            {
                uniform token info:id = "ND_rotate2d_vector2"
                float2 inputs:in.connect = </Root/Ground/FairXY.outputs:out>
                float inputs:amount.connect = </Root/Ground/Turn.outputs:out>
                float2 outputs:out
            }
            def Shader "RoughSpunParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Ground/RoughSpun.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "FairSpunParts"
            {
                uniform token info:id = "ND_separate2_vector2"
                float2 inputs:in.connect = </Root/Ground/FairSpun.outputs:out>
                float outputs:outx
                float outputs:outy
            }
            def Shader "RoughTurned"
            {
                uniform token info:id = "ND_combine3_vector3"
                float inputs:in1.connect = </Root/Ground/RoughSpunParts.outputs:outx>
                float inputs:in2.connect = </Root/Ground/RoughSpunParts.outputs:outy>
                float inputs:in3.connect = </Root/Ground/RoughParts.outputs:outz>
                float3 outputs:out
            }
            def Shader "FairTurned"
            {
                uniform token info:id = "ND_combine3_vector3"
                float inputs:in1.connect = </Root/Ground/FairSpunParts.outputs:outx>
                float inputs:in2.connect = </Root/Ground/FairSpunParts.outputs:outy>
                float inputs:in3.connect = </Root/Ground/FairParts.outputs:outz>
                float3 outputs:out
            }
            def Shader "NormalMix"
            {
                uniform token info:id = "ND_mix_vector3"
                float3 inputs:fg.connect = </Root/Ground/FairTurned.outputs:out>
                float3 inputs:bg.connect = </Root/Ground/RoughTurned.outputs:out>
                float inputs:mix.connect = </Root/Ground/FairwayW.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalHalfSum"
            {
                uniform token info:id = "ND_add_vector3"
                float3 inputs:in1.connect = </Root/Ground/FairTurned.outputs:out>
                float3 inputs:in2.connect = </Root/Ground/RoughTurned.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalHalf"
            {
                uniform token info:id = "ND_multiply_vector3FA"
                float3 inputs:in1.connect = </Root/Ground/NormalHalfSum.outputs:out>
                float inputs:in2 = 0.5
                float3 outputs:out
            }
            def Shader "NormalCut"
            {
                uniform token info:id = "ND_mix_vector3"
                float3 inputs:fg.connect = </Root/Ground/NormalHalf.outputs:out>
                float3 inputs:bg.connect = </Root/Ground/NormalMix.outputs:out>
                float inputs:mix.connect = </Root/Ground/FirstW.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalGrass"
            {
                uniform token info:id = "ND_normalize_vector3"
                float3 inputs:in.connect = </Root/Ground/NormalCut.outputs:out>
                float3 outputs:out
            }
            def Shader "GreenNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Ground.inputs:greenNormal>
                float2 inputs:texcoord.connect = </Root/Ground/GrassUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "GreenNormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Ground/GreenNormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "GreenDecoded"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Ground/GreenNormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "NormalPainted"
            {
                uniform token info:id = "ND_ifgreater_vector3"
                float inputs:value1.connect = </Root/Ground/PaintedW.outputs:out>
                float inputs:value2 = 0.5
                float3 inputs:in1 = (0, 0, 1)
                float3 inputs:in2.connect = </Root/Ground/NormalGrass.outputs:out>
                float3 outputs:out
            }
            def Shader "Normal"
            {
                uniform token info:id = "ND_mix_vector3"
                float3 inputs:fg.connect = </Root/Ground/GreenDecoded.outputs:out>
                float3 inputs:bg.connect = </Root/Ground/NormalPainted.outputs:out>
                float inputs:mix.connect = </Root/Ground/GreenWeight.outputs:out>
                float3 outputs:out
            }
            def Shader "RoughnessGrass"
            {
                uniform token info:id = "ND_mix_float"
                float inputs:fg = 0.85
                float inputs:bg = 0.92
                float inputs:mix.connect = </Root/Ground/FairwayW.outputs:out>
                float outputs:out
            }
            def Shader "RoughnessCut"
            {
                uniform token info:id = "ND_mix_float"
                float inputs:fg = 0.885
                float inputs:bg.connect = </Root/Ground/RoughnessGrass.outputs:out>
                float inputs:mix.connect = </Root/Ground/FirstW.outputs:out>
                float outputs:out
            }
            def Shader "Roughness"
            {
                uniform token info:id = "ND_ifgreater_float"
                float inputs:value1.connect = </Root/Ground/PaintedW.outputs:out>
                float inputs:value2 = 0.5
                float inputs:in1 = 0.9
                float inputs:in2.connect = </Root/Ground/RoughnessCut.outputs:out>
                float outputs:out
            }
            def Shader "Surface"
            {
                uniform token info:id = "ND_realitykit_pbr_surfaceshader"
                color3f inputs:baseColor.connect = </Root/Ground/Color.outputs:out>
                float3 inputs:normal.connect = </Root/Ground/Normal.outputs:out>
                float inputs:roughness.connect = </Root/Ground/Roughness.outputs:out>
                float inputs:metallic = 0
                float inputs:specular = 0.2
                token outputs:out
            }
        }
    }
    """
}
