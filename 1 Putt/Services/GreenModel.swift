import CoreGraphics
import Foundation
import RealityKit
import simd

/// The green model, fitted to the mapped outline. Its low front faces the tee, and its own
/// height is the rise of the putting surface.
nonisolated enum GreenShape {
    static let center = SIMD2<Double>(-0.1917, 0.2592)
    static let surfaceLift: Float = 0.008
    private static let binCount = 72

    static func outlineRadii(positions: [SIMD3<Float>]) -> [Double] {
        var radii = [Double](repeating: 0, count: binCount)
        for point in positions where point.y < 0.03 {
            let dx = Double(point.x) - center.x
            let dz = Double(point.z) - center.y
            let angle = atan2(dz, dx)
            let turns = (angle + .pi) / (2 * .pi) * Double(binCount)
            let index = Int(turns) % binCount
            radii[index] = max(radii[index], hypot(dx, dz))
        }
        for index in radii.indices where radii[index] < 1 {
            let previous = radii[(index + binCount - 1) % binCount]
            let next = radii[(index + 1) % binCount]
            radii[index] = max(previous, next, 1)
        }
        return radii
    }

    static func outlineRadius(angle: Double, radii: [Double]) -> Double {
        guard !radii.isEmpty else { return 1 }
        let turns = (angle + .pi) / (2 * .pi) * Double(radii.count)
        let wrapped = turns - floor(turns / Double(radii.count)) * Double(radii.count)
        let index = Int(wrapped) % radii.count
        let next = (index + 1) % radii.count
        let share = wrapped - floor(wrapped)
        return radii[index] * (1 - share) + radii[next] * share
    }

    /// Model +Z is the low front, so it points back toward the tee.
    static func turn(tee: CGPoint, pin: CGPoint) -> Double {
        atan2(Double(tee.y - pin.y), Double(tee.x - pin.x))
    }

    static func place(
        _ point: SIMD3<Float>, turn: Double, polygon: [CGPoint], center polyCenter: CGPoint, radii: [Double]
    ) -> SIMD2<Float> {
        let local = SIMD2(Double(point.x) - center.x, Double(point.z) - center.y)
        let spin = turn - .pi / 2
        let cosine = cos(spin), sine = sin(spin)
        let rotated = SIMD2(local.x * cosine - local.y * sine, local.x * sine + local.y * cosine)
        let radius = simd_length(rotated)
        let angle = atan2(local.y, local.x)
        let modelEdge = outlineRadius(angle: angle, radii: radii)
        let share = modelEdge > 0.01 ? radius / modelEdge : 0
        let direction = radius > 1e-4 ? rotated / radius : SIMD2(cos(turn), sin(turn))
        let edge = BunkerShape.edgeDistance(from: polyCenter, direction: direction, polygon: polygon)
        let distance = share <= 1 ? share * edge : edge + (radius - modelEdge) * (edge / max(modelEdge, 0.01))
        return SIMD2(
            Float(Double(polyCenter.x) + direction.x * distance),
            Float(Double(polyCenter.y) + direction.y * distance)
        )
    }

    static func height(modelY: Float, ground: Float) -> Float {
        ground + modelY + surfaceLift
    }
}

/// Height of the drawn green, so the ball, flag and rings sit on the putting surface.
nonisolated struct GreenSurface: Sendable {
    var polygon: [CGPoint]
    var bounds: CGRect
    var cell: Float
    var columns: Int
    var rows: Int
    var samples: [Float]

    func height(atX x: Float, z: Float) -> Float? {
        let point = CGPoint(x: Double(x), y: Double(z))
        guard CourseGeometry.pointInPolygon(point, polygon: polygon) else { return nil }
        let fx = (x - Float(bounds.minX)) / cell
        let fz = (z - Float(bounds.minY)) / cell
        let x0 = min(max(Int(fx), 0), columns - 1)
        let z0 = min(max(Int(fz), 0), rows - 1)
        let x1 = min(x0 + 1, columns - 1)
        let z1 = min(z0 + 1, rows - 1)
        let tx = min(max(fx - Float(x0), 0), 1)
        let tz = min(max(fz - Float(z0), 0), 1)
        let h00 = samples[z0 * columns + x0]
        let h10 = samples[z0 * columns + x1]
        let h01 = samples[z1 * columns + x0]
        let h11 = samples[z1 * columns + x1]
        let low = h00 * (1 - tx) + h10 * tx
        let high = h01 * (1 - tx) + h11 * tx
        return low * (1 - tz) + high * tz
    }
}

/// Draws the hole's green with the green model and the green grass tile.
final class GreenModel {
    struct Prepared: Sendable {
        var descriptor: MeshDescriptor
        var surface: GreenSurface
    }

    private struct Source {
        var positions: [SIMD3<Float>]
        var uvs: [SIMD2<Float>]
        var indices: [UInt32]
        var color: CGImage
        var normal: CGImage
        var radii: [Double]
    }

    private static var source: Source?
    private static var graph: ShaderGraphMaterial?

    static func prepared(for layout: HoleLayout, terrain: TerrainProvider) throws -> Prepared? {
        guard let area = layout.areas.first(where: { $0.kind == .green }) else { return nil }
        let source = try load()
        return warped(source, polygon: area.polygon, layout: layout, terrain: terrain)
    }

    static func entity(for layout: HoleLayout, terrain: TerrainProvider) async throws -> (Entity, GreenSurface)? {
        guard let prepared = try prepared(for: layout, terrain: terrain) else { return nil }
        let source = try load()
        let mesh = try await MeshResource(from: [prepared.descriptor])
        let entity = ModelEntity(mesh: mesh, materials: [try await material(source)])
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        return (entity, prepared.surface)
    }

    /// White on the putting surface, black on the fringe.
    static func puttingMask(from image: CGImage) -> CGImage? {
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
            let red = Float(pixels[index]), green = Float(pixels[index + 1])
            let light = min(1, max(0, (green - 132) / 28))
            let lead = min(1, max(0, (green - red - 28) / 18))
            let edge = light * lead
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

    private static func load() throws -> Source {
        if let source { return source }
        let model = try GLBAsset.load("green")
        guard model.images.count >= 2 else { throw CocoaError(.fileReadCorruptFile) }
        let loaded = Source(
            positions: model.positions, uvs: model.uvs, indices: model.indices,
            color: model.images[0], normal: model.images[1],
            radii: GreenShape.outlineRadii(positions: model.positions)
        )
        source = loaded
        return loaded
    }

    private static func material(_ source: Source) async throws -> any Material {
        do {
            if graph == nil {
                graph = try await ShaderGraphMaterial(named: "/Root/Green", from: Data(shader.utf8))
            }
            guard var material = graph, let maskImage = puttingMask(from: source.color) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let color = try await TextureResource(
                image: source.color, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
            )
            let normal = try await TextureResource(
                image: source.normal, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll)
            )
            let mask = try await TextureResource(
                image: maskImage, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll)
            )
            let tile = try GLBAsset.load("green_tile")
            guard tile.images.count >= 2 else { throw CocoaError(.fileReadCorruptFile) }
            let tileColor = try await TextureResource(
                image: tile.images[0], options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
            )
            let tileNormal = try await TextureResource(
                image: tile.images[1], options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll)
            )
            try material.setParameter(name: "greenColor", value: .textureResource(color))
            try material.setParameter(name: "greenNormal", value: .textureResource(normal))
            try material.setParameter(name: "puttingMask", value: .textureResource(mask))
            try material.setParameter(name: "tileColor", value: .textureResource(tileColor))
            try material.setParameter(name: "tileNormal", value: .textureResource(tileNormal))
            graph = material
            return material
        } catch {
            print("Green detail unavailable: \(error)")
            return try await plain(source)
        }
    }

    private static func plain(_ source: Source) async throws -> PhysicallyBasedMaterial {
        let color = try await TextureResource(
            image: source.color, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        )
        let normal = try await TextureResource(
            image: source.normal, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll)
        )
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(texture: .init(color))
        material.normal = .init(texture: .init(normal))
        material.roughness = 0.75
        material.metallic = 0.0
        return material
    }

    private static func warped(
        _ source: Source, polygon: [CGPoint], layout: HoleLayout, terrain: TerrainProvider
    ) -> Prepared {
        let middle = CourseGeometry.centroid(of: polygon)
        let bounds = polygon.reduce(into: CGRect.null) { $0 = $0.union(CGRect(origin: $1, size: .zero)) }
        let center = CourseGeometry.pointInPolygon(middle, polygon: polygon)
            ? middle
            : CGPoint(x: bounds.midX, y: bounds.midY)
        let turn = GreenShape.turn(
            tee: CGPoint(x: layout.tee.x, y: layout.tee.y),
            pin: CGPoint(x: layout.pin.x, y: layout.pin.y)
        )
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(source.positions.count)
        for point in source.positions {
            let placed = GreenShape.place(point, turn: turn, polygon: polygon, center: center, radii: source.radii)
            let ground = terrain.height(atX: placed.x, z: placed.y)
            positions.append(SIMD3(placed.x, GreenShape.height(modelY: point.y, ground: ground), placed.y))
        }
        var normals = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for index in stride(from: 0, to: source.indices.count, by: 3) {
            let i0 = Int(source.indices[index]), i1 = Int(source.indices[index + 1]), i2 = Int(source.indices[index + 2])
            let face = simd_cross(positions[i1] - positions[i0], positions[i2] - positions[i0])
            normals[i0] += face
            normals[i1] += face
            normals[i2] += face
        }
        for index in normals.indices {
            let length = simd_length(normals[index])
            normals[index] = length > 1e-5 ? normals[index] / length : SIMD3(0, 1, 0)
        }
        var descriptor = MeshDescriptor(name: "green")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(source.uvs)
        descriptor.primitives = .triangles(source.indices)
        return Prepared(descriptor: descriptor, surface: surface(polygon: polygon, positions: positions))
    }

    private static func surface(polygon: [CGPoint], positions: [SIMD3<Float>]) -> GreenSurface {
        let bounds = polygon.reduce(into: CGRect.null) { $0 = $0.union(CGRect(origin: $1, size: .zero)) }
            .insetBy(dx: -1, dy: -1)
        let cell: Float = 0.5
        let columns = max(2, Int((Float(bounds.width) / cell).rounded(.up)) + 1)
        let rows = max(2, Int((Float(bounds.height) / cell).rounded(.up)) + 1)
        var samples = [Float](repeating: -.greatestFiniteMagnitude, count: columns * rows)
        for point in positions {
            let column = min(max(Int(((point.x - Float(bounds.minX)) / cell).rounded()), 0), columns - 1)
            let row = min(max(Int(((point.z - Float(bounds.minY)) / cell).rounded()), 0), rows - 1)
            let index = row * columns + column
            samples[index] = max(samples[index], point.y)
        }
        for _ in 0..<3 {
            var next = samples
            for row in 0..<rows {
                for column in 0..<columns {
                    let index = row * columns + column
                    guard samples[index] == -.greatestFiniteMagnitude else { continue }
                    var sum: Float = 0
                    var count: Float = 0
                    for dz in -1...1 {
                        for dx in -1...1 {
                            let c = column + dx, r = row + dz
                            guard c >= 0, r >= 0, c < columns, r < rows else { continue }
                            let value = samples[r * columns + c]
                            guard value > -.greatestFiniteMagnitude / 2 else { continue }
                            sum += value
                            count += 1
                        }
                    }
                    if count > 0 { next[index] = sum / count }
                }
            }
            samples = next
        }
        for index in samples.indices where samples[index] < -1000 { samples[index] = GreenShape.surfaceLift }
        return GreenSurface(
            polygon: polygon, bounds: bounds, cell: cell, columns: columns, rows: rows, samples: samples
        )
    }

    private static let shader = """
    #usda 1.0
    (
        defaultPrim = "Root"
        metersPerUnit = 1
        upAxis = "Y"
    )

    def Xform "Root"
    {
        def Material "Green"
        {
            asset inputs:greenColor ( colorSpace = "srgb_texture" )
            asset inputs:greenNormal ( colorSpace = "raw" )
            asset inputs:puttingMask ( colorSpace = "raw" )
            asset inputs:tileColor ( colorSpace = "srgb_texture" )
            asset inputs:tileNormal ( colorSpace = "raw" )
            token outputs:mtlx:surface.connect = </Root/Green/Surface.outputs:out>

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
                float3 inputs:in.connect = </Root/Green/WorldPosition.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "WorldXZ"
            {
                uniform token info:id = "ND_combine2_vector2"
                float inputs:in1.connect = </Root/Green/WorldParts.outputs:outx>
                float inputs:in2.connect = </Root/Green/WorldParts.outputs:outz>
                float2 outputs:out
            }
            def Shader "TileUV"
            {
                uniform token info:id = "ND_divide_vector2FA"
                float2 inputs:in1.connect = </Root/Green/WorldXZ.outputs:out>
                float inputs:in2 = 4
                float2 outputs:out
            }
            def Shader "ModelColor"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Green.inputs:greenColor>
                float2 inputs:texcoord.connect = </Root/Green/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                int inputs:max_anisotropy = 8
                color3f outputs:out
            }
            def Shader "TileSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Green.inputs:tileColor>
                float2 inputs:texcoord.connect = </Root/Green/TileUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "MaskSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Green.inputs:puttingMask>
                float2 inputs:texcoord.connect = </Root/Green/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color3f outputs:out
            }
            def Shader "MaskParts"
            {
                uniform token info:id = "ND_separate3_vector3"
                color3f inputs:in.connect = </Root/Green/MaskSample.outputs:out>
                float outputs:outx
                float outputs:outy
                float outputs:outz
            }
            def Shader "Color"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Green/TileSample.outputs:out>
                color3f inputs:bg.connect = </Root/Green/ModelColor.outputs:out>
                float inputs:mix.connect = </Root/Green/MaskParts.outputs:outx>
                color3f outputs:out
            }
            def Shader "ModelNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Green.inputs:greenNormal>
                float2 inputs:texcoord.connect = </Root/Green/Coordinates.outputs:out>
                string inputs:u_wrap_mode = "clamp_to_edge"
                string inputs:v_wrap_mode = "clamp_to_edge"
                color3f outputs:out
            }
            def Shader "TileNormalSample"
            {
                uniform token info:id = "ND_RealityKitTexture2D_color3"
                asset inputs:file.connect = </Root/Green.inputs:tileNormal>
                float2 inputs:texcoord.connect = </Root/Green/TileUV.outputs:out>
                string inputs:u_wrap_mode = "repeat"
                string inputs:v_wrap_mode = "repeat"
                string inputs:mip_filter = "linear"
                int inputs:max_anisotropy = 16
                color3f outputs:out
            }
            def Shader "NormalSample"
            {
                uniform token info:id = "ND_mix_color3"
                color3f inputs:fg.connect = </Root/Green/TileNormalSample.outputs:out>
                color3f inputs:bg.connect = </Root/Green/ModelNormalSample.outputs:out>
                float inputs:mix.connect = </Root/Green/MaskParts.outputs:outx>
                color3f outputs:out
            }
            def Shader "NormalVector"
            {
                uniform token info:id = "ND_convert_color3_vector3"
                color3f inputs:in.connect = </Root/Green/NormalSample.outputs:out>
                float3 outputs:out
            }
            def Shader "Normal"
            {
                uniform token info:id = "ND_normal_map_decode"
                float3 inputs:in.connect = </Root/Green/NormalVector.outputs:out>
                float3 outputs:out
            }
            def Shader "Surface"
            {
                uniform token info:id = "ND_realitykit_pbr_surfaceshader"
                color3f inputs:baseColor.connect = </Root/Green/Color.outputs:out>
                float3 inputs:normal.connect = </Root/Green/Normal.outputs:out>
                float inputs:roughness = 0.75
                float inputs:metallic = 0
                float inputs:specular = 0.25
                token outputs:out
            }
        }
    }
    """
}
