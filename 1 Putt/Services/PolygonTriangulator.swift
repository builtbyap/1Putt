import CoreGraphics
import Foundation

/// Ear-clipping triangulation for simple polygons. Inner rings are not supported.
nonisolated enum PolygonTriangulator {
    struct Result: Equatable, Sendable {
        /// The cleaned outline, always counter-clockwise.
        var points: [CGPoint]
        /// Three indices per triangle, counter-clockwise.
        var indices: [Int]
    }

    static func triangulate(_ polygon: [CGPoint]) -> Result {
        var points = cleaned(polygon)
        guard points.count >= 3 else { return Result(points: [], indices: []) }
        if signedArea(points) < 0 { points.reverse() }

        var remaining = Array(points.indices)
        var indices: [Int] = []
        indices.reserveCapacity((points.count - 2) * 3)

        var cursor = 0
        var misses = 0
        while remaining.count > 3 {
            let count = remaining.count
            cursor %= count
            let previous = remaining[(cursor + count - 1) % count]
            let current = remaining[cursor]
            let next = remaining[(cursor + 1) % count]

            // Self-touching outlines can run out of clean ears. After a full pass without
            // one, accept any convex corner so the loop always finishes.
            let relaxed = misses >= count
            if isEar(previous, current, next, remaining: remaining, points: points, relaxed: relaxed) || misses >= count * 2 {
                if cross(points[previous], points[current], points[next]) > 0 {
                    indices.append(contentsOf: [previous, current, next])
                }
                remaining.remove(at: cursor)
                misses = 0
            } else {
                cursor += 1
                misses += 1
            }
        }
        if cross(points[remaining[0]], points[remaining[1]], points[remaining[2]]) > 0 {
            indices.append(contentsOf: remaining)
        }
        return Result(points: points, indices: indices)
    }

    /// Positive for counter-clockwise outlines.
    static func signedArea(_ polygon: [CGPoint]) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var sum = 0.0
        for index in polygon.indices {
            let a = polygon[index]
            let b = polygon[(index + 1) % polygon.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    /// Drops repeated points (OSM closes a ring by repeating the first one) and straight-line points.
    private static func cleaned(_ polygon: [CGPoint]) -> [CGPoint] {
        var points: [CGPoint] = []
        for point in polygon where points.last.map({ hypot($0.x - point.x, $0.y - point.y) > 1e-6 }) ?? true {
            points.append(point)
        }
        while points.count > 1, let first = points.first, let last = points.last,
              hypot(first.x - last.x, first.y - last.y) <= 1e-6 {
            points.removeLast()
        }
        guard points.count > 3 else { return points }
        let count = points.count
        let kept = points.indices.filter { index in
            abs(cross(points[(index + count - 1) % count], points[index], points[(index + 1) % count])) > 1e-9
        }
        return kept.count >= 3 ? kept.map { points[$0] } : []
    }

    private static func isEar(
        _ previous: Int, _ current: Int, _ next: Int,
        remaining: [Int], points: [CGPoint], relaxed: Bool
    ) -> Bool {
        let a = points[previous], b = points[current], c = points[next]
        guard cross(a, b, c) > 0 else { return false }
        if relaxed { return true }
        for index in remaining where index != previous && index != current && index != next {
            let point = points[index]
            // A vertex that sits exactly on a corner belongs to a self-touching outline.
            if point == a || point == b || point == c { continue }
            if cross(a, b, point) >= 0, cross(b, c, point) >= 0, cross(c, a, point) >= 0 {
                return false
            }
        }
        return true
    }

    private static func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }
}
