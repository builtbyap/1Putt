import CoreGraphics
import Foundation
import RealityKit
import UIKit
import simd

/// The tee-box model, fitted to each mapped tee. The long side of the model runs along Z,
/// and the base of the pad is the outline that meets the mapping.
nonisolated enum TeeBoxShape {
    static let center = SIMD2<Double>(-0.025, -0.025)
    /// Top of the pad above its base, in the model's own meters.
    static let rise: Float = 0.375
    /// How far the pad sits above the ground, so the two surfaces don't flicker.
    static let surfaceLift: Float = 0.012
    /// A mapped tee this close to the tee point is the box the golfer stands on.
    static let startReachMeters = 12.0
    static let nativeHalfWidth = 6.875
    static let nativeHalfLength = 9.875
    private static let binCount = 72

    /// Farthest base vertex in each direction, measured from the model center.
    static func outlineRadii(positions: [SIMD3<Float>]) -> [Double] {
        var radii = [Double](repeating: 0, count: binCount)
        for point in positions where point.y < 0.02 {
            let dx = Double(point.x) - center.x
            let dz = Double(point.z) - center.y
            let angle = atan2(dz, dx)
            let turns = (angle + .pi) / (2 * .pi) * Double(binCount)
            let index = Int(turns) % binCount
            radii[index] = max(radii[index], hypot(dx, dz))
        }
        for index in radii.indices where radii[index] < 0.5 {
            let previous = radii[(index + binCount - 1) % binCount]
            let next = radii[(index + 1) % binCount]
            radii[index] = max(previous, next, 0.5)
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

    /// Mapped tees for this hole, plus a box at the tee point when none of them reach the start.
    static func boxes(for layout: HoleLayout) -> [[CGPoint]] {
        let tee = CGPoint(x: layout.tee.x, y: layout.tee.y)
        let pin = CGPoint(x: layout.pin.x, y: layout.pin.y)
        var kept = layout.areas.compactMap { area -> [CGPoint]? in
            guard area.kind == .tee, belongs(area.polygon, tee: tee, pin: pin) else { return nil }
            return area.polygon
        }
        let covered = kept.contains {
            CourseGeometry.pointInPolygon(tee, polygon: $0)
                || CourseGeometry.distance(tee, toPolygon: $0) < startReachMeters
        }
        if !covered { kept.append(fallback(tee: layout.tee, pin: layout.pin)) }
        return kept
    }

    /// A tee nearer this hole's start than its pin. Tees that landed on the green belong to another hole.
    static func belongs(_ polygon: [CGPoint], tee: CGPoint, pin: CGPoint) -> Bool {
        guard polygon.count >= 3 else { return false }
        if CourseGeometry.pointInPolygon(tee, polygon: polygon) { return true }
        let middle = CourseGeometry.centroid(of: polygon)
        let toTee = hypot(Double(middle.x - tee.x), Double(middle.y - tee.y))
        let toPin = hypot(Double(middle.x - pin.x), Double(middle.y - pin.y))
        return toTee < toPin
    }

    /// Native-size pad at the tee point, long side toward the pin.
    static func fallback(tee: HoleLayout.Point, pin: HoleLayout.Point) -> [CGPoint] {
        let along = pin - tee
        let length = simd_length(along)
        let forward = length > 1e-3 ? along / length : HoleLayout.Point(0, -1)
        let side = HoleLayout.Point(-forward.y, forward.x)
        func corner(_ across: Double, _ down: Double) -> CGPoint {
            CGPoint(
                x: tee.x + side.x * across + forward.x * down,
                y: tee.y + side.y * across + forward.y * down
            )
        }
        return [
            corner(-nativeHalfWidth, -nativeHalfLength),
            corner(nativeHalfWidth, -nativeHalfLength),
            corner(nativeHalfWidth, nativeHalfLength),
            corner(-nativeHalfWidth, nativeHalfLength)
        ]
    }

    /// Long side of the outline, pointed toward the pin.
    static func turn(for polygon: [CGPoint], tee: CGPoint, pin: CGPoint) -> Double {
        var axis = BunkerShape.longAxis(polygon)
        let along = SIMD2(Double(pin.x - tee.x), Double(pin.y - tee.y))
        if axis.x * along.x + axis.y * along.y < 0 { axis = -axis }
        return atan2(axis.y, axis.x)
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

    /// Extra height so a ball on a tee box sits on the pad.
    static func standingOffset(at point: HoleLayout.Point, boxes: [[CGPoint]]) -> Float {
        let location = CGPoint(x: point.x, y: point.y)
        let onPad = boxes.contains { CourseGeometry.pointInPolygon(location, polygon: $0) }
        return onPad ? rise + surfaceLift : 0
    }
}

/// Draws each tee box for the hole with the tee model, sized to that outline.
final class TeeBoxModel {
    private struct Source {
        var positions: [SIMD3<Float>]
        var uvs: [SIMD2<Float>]
        var indices: [UInt32]
        var color: CGImage
        var normal: CGImage
        var radii: [Double]
    }

    private static var source: Source?

    static func entities(for layout: HoleLayout, terrain: TerrainProvider) async throws -> [Entity] {
        let boxes = TeeBoxShape.boxes(for: layout)
        guard !boxes.isEmpty else { return [] }
        let source = try load()
        let material = try await material(source)
        let tee = CGPoint(x: layout.tee.x, y: layout.tee.y)
        let pin = CGPoint(x: layout.pin.x, y: layout.pin.y)
        var drawn: [Entity] = []
        drawn.reserveCapacity(boxes.count)
        for polygon in boxes {
            let descriptor = warped(source, polygon: polygon, tee: tee, pin: pin, terrain: terrain)
            let mesh = try await MeshResource(from: [descriptor])
            let entity = ModelEntity(mesh: mesh, materials: [material])
            drawn.append(entity)
        }
        return drawn
    }

    private static func load() throws -> Source {
        if let source { return source }
        let model = try GLBAsset.load("tee_box")
        guard model.images.count >= 2 else { throw CocoaError(.fileReadCorruptFile) }
        let loaded = Source(
            positions: model.positions, uvs: model.uvs, indices: model.indices,
            color: model.images[0], normal: model.images[1],
            radii: TeeBoxShape.outlineRadii(positions: model.positions)
        )
        source = loaded
        return loaded
    }

    private static func material(_ source: Source) async throws -> PhysicallyBasedMaterial {
        let color = try await TextureResource(
            image: source.color, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        )
        let normal = try await TextureResource(
            image: source.normal, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll)
        )
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(texture: .init(color))
        material.normal = .init(texture: .init(normal))
        material.roughness = 0.88
        material.metallic = 0.0
        return material
    }

    private static func warped(
        _ source: Source, polygon: [CGPoint], tee: CGPoint, pin: CGPoint, terrain: TerrainProvider
    ) -> MeshDescriptor {
        let middle = CourseGeometry.centroid(of: polygon)
        let bounds = polygon.reduce(into: CGRect.null) { $0 = $0.union(CGRect(origin: $1, size: .zero)) }
        let center = CourseGeometry.pointInPolygon(middle, polygon: polygon)
            ? middle
            : CGPoint(x: bounds.midX, y: bounds.midY)
        let turn = TeeBoxShape.turn(for: polygon, tee: tee, pin: pin)
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(source.positions.count)
        for point in source.positions {
            let placed = TeeBoxShape.place(point, turn: turn, polygon: polygon, center: center, radii: source.radii)
            let ground = terrain.height(atX: placed.x, z: placed.y)
            positions.append(SIMD3(placed.x, TeeBoxShape.height(modelY: point.y, ground: ground), placed.y))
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
        var descriptor = MeshDescriptor(name: "tee")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(source.uvs)
        descriptor.primitives = .triangles(source.indices)
        return descriptor
    }
}
