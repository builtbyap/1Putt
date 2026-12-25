import CoreGraphics
import Foundation
import RealityKit
import simd

/// The sand outline of `Bunker.usdz`, measured from its texture. Angles start at -pi and run
/// around the sand, in the model's own meters.
nonisolated enum BunkerShape {
    static let sandCenter = SIMD2<Double>(-0.0079, -0.6433)
    static let floorDepth = 0.4946
    static let lipHeight = 0.5792
    /// How far the drawn sand sits above the dug ground, so the two surfaces don't flicker.
    static let surfaceLift: Float = 0.004
    static let sandRadii: [Double] = [
        8.244, 8.870, 8.478, 8.248, 8.163, 7.803, 7.917, 7.726, 7.233, 7.030, 7.084, 6.411,
        6.010, 5.622, 4.849, 4.366, 4.340, 4.005, 4.100, 4.043, 4.379, 4.743, 5.107, 5.581,
        5.981, 6.828, 7.020, 7.119, 7.403, 7.374, 8.030, 8.170, 8.197, 8.480, 8.851, 9.029,
        8.978, 8.810, 8.337, 7.739, 7.281, 7.131, 6.653, 5.902, 5.441, 5.001, 4.880, 4.858,
        4.943, 4.857, 4.900, 4.977, 5.063, 5.023, 4.943, 4.912, 4.972, 5.121, 5.214, 5.185,
        5.151, 5.127, 5.413, 5.587, 5.629, 6.015, 6.917, 7.630, 7.835, 7.807, 8.001, 8.160
    ]

    static func sandRadius(angle: Double) -> Double {
        let turns = (angle + .pi) / (2 * .pi) * Double(sandRadii.count)
        let wrapped = turns - floor(turns / Double(sandRadii.count)) * Double(sandRadii.count)
        let index = Int(wrapped) % sandRadii.count
        let next = (index + 1) % sandRadii.count
        let share = wrapped - floor(wrapped)
        return sandRadii[index] * (1 - share) + sandRadii[next] * share
    }

    /// Turns the mapped outline so its long side follows the model's long side.
    static func turn(for polygon: [CGPoint]) -> Double {
        let axis = longAxis(polygon)
        return atan2(axis.y, axis.x)
    }

    static func longAxis(_ polygon: [CGPoint]) -> SIMD2<Double> {
        let center = CourseGeometry.centroid(of: polygon)
        var xx = 0.0, xz = 0.0, zz = 0.0
        for point in polygon {
            let dx = Double(point.x - center.x), dz = Double(point.y - center.y)
            xx += dx * dx
            xz += dx * dz
            zz += dz * dz
        }
        let angle = 0.5 * atan2(2 * xz, xx - zz)
        return SIMD2(cos(angle), sin(angle))
    }

    /// Distance from `origin` to the polygon edge along `direction`.
    static func edgeDistance(from origin: CGPoint, direction: SIMD2<Double>, polygon: [CGPoint]) -> Double {
        var best = 0.0
        let start = SIMD2(Double(origin.x), Double(origin.y))
        for index in polygon.indices {
            let a = polygon[index], b = polygon[(index + 1) % polygon.count]
            let edge = SIMD2(Double(b.x - a.x), Double(b.y - a.y))
            let offset = SIMD2(Double(a.x) - start.x, Double(a.y) - start.y)
            let cross = direction.x * edge.y - direction.y * edge.x
            guard abs(cross) > 1e-9 else { continue }
            let along = (offset.x * edge.y - offset.y * edge.x) / cross
            let onEdge = (offset.x * direction.y - offset.y * direction.x) / cross
            if along > best, (0...1).contains(onEdge) { best = along }
        }
        if best > 0.05 { return best }
        return max(Double(hypot(direction.x, direction.y)), 0.05)
    }

    /// Places one model point on a mapped bunker. Sand stays inside the outline, and the grass
    /// collar keeps the model's own margin, scaled with the bunker.
    static func place(
        _ point: SIMD3<Float>, turn: Double, polygon: [CGPoint], center: CGPoint
    ) -> SIMD2<Float> {
        let local = SIMD2(Double(point.x) - sandCenter.x, Double(point.z) - sandCenter.y)
        let cosine = cos(turn), sine = sin(turn)
        let rotated = SIMD2(local.x * cosine - local.y * sine, local.x * sine + local.y * cosine)
        let radius = simd_length(rotated)
        let angle = atan2(local.y, local.x)
        let sand = sandRadius(angle: angle)
        let share = sand > 0.01 ? radius / sand : 0
        let direction = radius > 1e-4 ? rotated / radius : SIMD2(1, 0)
        let edge = edgeDistance(from: center, direction: direction, polygon: polygon)
        let distance = share <= 1 ? share * edge : edge + (radius - sand) * (edge / sand)
        return SIMD2(Float(Double(center.x) + direction.x * distance), Float(Double(center.y) + direction.y * distance))
    }

    /// Bowl depth follows the dug ground. The lip keeps the model's rise, scaled with that depth.
    static func height(modelY: Float, ground: Float, depth: Double) -> Float {
        if modelY <= 0 { return ground + surfaceLift }
        let lip = min(0.72, max(0.16, depth * 0.5))
        return ground + Float(Double(modelY) / lipHeight * lip) + surfaceLift
    }
}

/// Draws each mapped bunker with the sand model, sized and deepened from that outline.
final class BunkerModel {
    private struct Source {
        var positions: [SIMD3<Float>]
        var uvs: [SIMD2<Float>]
        var indices: [UInt32]
        var materials: [any Material]
    }

    private static var source: Source?

    static func entities(for terrain: BunkerTerrain) async throws -> [Entity] {
        guard !terrain.bunkers.isEmpty else { return [] }
        let source = try await load()
        var drawn: [Entity] = []
        drawn.reserveCapacity(terrain.bunkers.count)
        for bunker in terrain.bunkers {
            let descriptor = warped(source, bunker: bunker, terrain: terrain)
            let mesh = try await MeshResource(from: [descriptor])
            let entity = ModelEntity(mesh: mesh, materials: source.materials)
            drawn.append(entity)
        }
        return drawn
    }

    private static func load() async throws -> Source {
        if let source { return source }
        let root = try await Entity(named: "Bunker", in: .main)
        guard let model = firstModel(in: root), let mesh = model.model?.mesh else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var positions: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []
        let toRoot = model.transformMatrix(relativeTo: root)
        for modelPart in mesh.contents.models {
            for part in modelPart.parts {
                let base = UInt32(positions.count)
                let partUVs = part.textureCoordinates.map { Array($0) } ?? []
                for (index, position) in part.positions.enumerated() {
                    let world = toRoot * SIMD4(position.x, position.y, position.z, 1)
                    positions.append(SIMD3(world.x, world.y, world.z))
                    uvs.append(index < partUVs.count ? partUVs[index] : .zero)
                }
                if let triangles = part.triangleIndices {
                    indices.append(contentsOf: triangles.map { base + $0 })
                }
            }
        }
        guard !positions.isEmpty, !indices.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let loaded = Source(
            positions: positions, uvs: uvs, indices: indices,
            materials: model.model?.materials ?? []
        )
        source = loaded
        return loaded
    }

    private static func firstModel(in entity: Entity) -> ModelEntity? {
        if let model = entity as? ModelEntity, model.model != nil { return model }
        for child in entity.children {
            if let model = firstModel(in: child) { return model }
        }
        return nil
    }

    private static func warped(_ source: Source, bunker: BunkerTerrain.Bunker, terrain: BunkerTerrain) -> MeshDescriptor {
        let polygon = bunker.polygon
        let middle = CourseGeometry.centroid(of: polygon)
        let center = CourseGeometry.pointInPolygon(middle, polygon: polygon)
            ? middle
            : CGPoint(x: bunker.bounds.midX, y: bunker.bounds.midY)
        let turn = BunkerShape.turn(for: polygon)
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(source.positions.count)
        for point in source.positions {
            let placed = BunkerShape.place(point, turn: turn, polygon: polygon, center: center)
            let ground = terrain.height(atX: placed.x, z: placed.y)
            positions.append(SIMD3(placed.x, BunkerShape.height(modelY: point.y, ground: ground, depth: bunker.depth), placed.y))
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
        var descriptor = MeshDescriptor(name: "bunker")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(source.uvs)
        descriptor.primitives = .triangles(source.indices)
        return descriptor
    }
}
