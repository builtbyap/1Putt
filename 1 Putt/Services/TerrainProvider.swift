import CoreGraphics
import Foundation
import simd

/// Ground height in meters at a point in the 3D hole frame. Gameplay and rendering both
/// ask this for every placement, so real elevation can be added later.
nonisolated protocol TerrainProvider: Sendable {
    func height(atX x: Float, z: Float) -> Float
}

nonisolated struct FlatTerrain: TerrainProvider {
    func height(atX x: Float, z: Float) -> Float { 0 }
}

/// Level ground with every bunker dug out. Maps don't record how deep a bunker is, so the
/// depth follows usual course design: deep beside a green, shallow along a fairway, and never
/// deeper than its size allows with a face that sand would hold.
nonisolated struct BunkerTerrain: TerrainProvider {
    static let greensideDepth = 1.4
    static let fairwayDepth = 0.8
    /// Bunkers with an edge this close to a green count as greenside.
    static let greensideMeters = 20.0
    /// How far the sand face runs in from the edge.
    static let wallMeters = 2.2
    /// Deepest the floor can be for each meter of face.
    static let maxDepthPerWallMeter = 0.65
    /// The side facing the green is this much deeper, the opposite side this much shallower.
    static let tilt = 0.2

    struct Bunker: Sendable {
        let polygon: [CGPoint]
        let bounds: CGRect
        let depth: Double
        let wall: Double
        let center: SIMD2<Double>
        /// Unit vector toward the pin.
        let toPin: SIMD2<Double>
        let reach: Double

        func depth(at point: CGPoint) -> Double {
            guard bounds.contains(point), CourseGeometry.pointInPolygon(point, polygon: polygon) else { return 0 }
            let inside = BunkerTerrain.distanceToEdge(point, polygon: polygon)
            let share = min(inside / wall, 1)
            let along = simd_dot(SIMD2(point.x, point.y) - center, toPin) / reach
            return depth * share * share * (3 - 2 * share) * (1 + BunkerTerrain.tilt * min(max(along, -1), 1))
        }
    }

    let bunkers: [Bunker]

    init(layout: HoleLayout) {
        let greens = layout.areas.filter { $0.kind == .green }
        bunkers = layout.areas.filter { $0.kind == .bunker }.map { area in
            let nearGreen = greens.contains { green in
                area.polygon.contains { CourseGeometry.distance($0, toPolygon: green.polygon) < Self.greensideMeters }
            }
            let wall = min(Self.wallMeters, max(Self.innerRadius(of: area) * 0.75, 0.3))
            let middle = CourseGeometry.centroid(of: area.polygon)
            let center = SIMD2(Double(middle.x), Double(middle.y))
            let offset = layout.pin - center
            let distance = simd_length(offset)
            return Bunker(
                polygon: area.polygon,
                bounds: area.bounds,
                depth: min(nearGreen ? Self.greensideDepth : Self.fairwayDepth, wall * Self.maxDepthPerWallMeter),
                wall: wall,
                center: center,
                toPin: distance > 0.01 ? offset / distance : SIMD2(0, -1),
                reach: max(area.bounds.width, area.bounds.height) / 2 + 0.01
            )
        }
    }

    func height(atX x: Float, z: Float) -> Float {
        let point = CGPoint(x: Double(x), y: Double(z))
        var deepest = 0.0
        for bunker in bunkers { deepest = max(deepest, bunker.depth(at: point)) }
        return Float(-deepest)
    }

    /// True when a square cell touches a bunker, so the ground there needs fine triangles.
    func isShaped(center: CGPoint, size: Double) -> Bool {
        let reach = size * 0.75
        return bunkers.contains { bunker in
            bunker.bounds.insetBy(dx: -reach, dy: -reach).contains(center)
                && CourseGeometry.distance(center, toPolygon: bunker.polygon) <= reach
        }
    }

    /// Distance to the outline, for points on either side of it.
    static func distanceToEdge(_ point: CGPoint, polygon: [CGPoint]) -> Double {
        var best = Double.infinity
        var previous = polygon[polygon.count - 1]
        for corner in polygon {
            best = min(best, CourseGeometry.distance(point, toSegment: previous, corner))
            previous = corner
        }
        return best
    }

    /// Radius of about the largest circle that fits inside.
    private static func innerRadius(of area: HoleLayout.Area) -> Double {
        var best = 0.0
        let steps = 16
        for row in 0...steps {
            for column in 0...steps {
                let point = CGPoint(
                    x: area.bounds.minX + area.bounds.width * Double(column) / Double(steps),
                    y: area.bounds.minY + area.bounds.height * Double(row) / Double(steps)
                )
                if area.contains(point) { best = max(best, distanceToEdge(point, polygon: area.polygon)) }
            }
        }
        return best
    }
}
