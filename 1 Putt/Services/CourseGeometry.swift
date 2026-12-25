import CoreGraphics
import Foundation

/// Pure golf-course geometry. All yard coordinates use the hole frame:
/// tee at the origin, tee→green bearing pointing toward +y.
nonisolated enum CourseGeometry {
    struct LatLon: Equatable {
        var lat: Double
        var lon: Double
    }

    static let metersPerYard = 0.9144
    static let metersPerDegreeLat = 110_540.0
    static let metersPerDegreeLon = 111_320.0
    static let assignmentYards = 60.0
    /// Trees are scenery, so they are kept further from the hole line than playing surfaces.
    static let treeYards = 100.0
    /// Trees from the canopy map reach further out, so the hole has a wooded backdrop.
    static let canopyYards = 150.0
    /// No canopy tree is placed this close to the line a hole is played along.
    static let clearLineYards = 13.0
    /// A fairway drawn for a hole that has none: where it starts, how far short of the end of
    /// the hole line it stops, and half its width.
    static let fairwayStartYards = 120.0
    static let fairwayGapToPinYards = 25.0
    static let fairwayHalfWidthYards = 16.0

    /// Equirectangular projection around `origin`. +x is east, +y is north, in yards.
    static func project(_ point: LatLon, origin: LatLon) -> CGPoint {
        let lat0 = origin.lat * .pi / 180
        let dLon = point.lon - origin.lon
        let dLat = point.lat - origin.lat
        let xMeters = dLon * cos(lat0) * metersPerDegreeLon
        let yMeters = dLat * metersPerDegreeLat
        return CGPoint(x: xMeters / metersPerYard, y: yMeters / metersPerYard)
    }

    /// Rotates a tee-relative point so `green` lands on the +y axis.
    static func rotateToGreen(_ point: CGPoint, green: CGPoint) -> CGPoint {
        let length = hypot(green.x, green.y)
        guard length > 0 else { return point }
        let cosPhi = green.y / length
        let sinPhi = green.x / length
        return CGPoint(
            x: point.x * cosPhi - point.y * sinPhi,
            y: point.x * sinPhi + point.y * cosPhi
        )
    }

    /// Projects `point` into the hole frame for a tee and green-end coordinate.
    static func toHoleYards(_ point: LatLon, tee: LatLon, greenEnd: LatLon) -> CGPoint {
        let local = project(point, origin: tee)
        let green = project(greenEnd, origin: tee)
        return rotateToGreen(local, green: green)
    }

    static func yardsBetween(_ a: LatLon, _ b: LatLon) -> Double {
        let projected = project(b, origin: a)
        return hypot(projected.x, projected.y)
    }

    static func pointInPolygon(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            let intersects = ((pi.y > point.y) != (pj.y > point.y))
                && (point.x < (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y) + pi.x)
            if intersects { inside.toggle() }
            j = i
        }
        return inside
    }

    static func distance(_ point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        if lengthSquared == 0 {
            return hypot(point.x - a.x, point.y - a.y)
        }
        let t = max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
        let closest = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(point.x - closest.x, point.y - closest.y)
    }

    static func distance(_ point: CGPoint, toPolyline line: [CGPoint]) -> Double {
        guard let first = line.first else { return .infinity }
        if line.count == 1 {
            return hypot(point.x - first.x, point.y - first.y)
        }
        var best = Double.infinity
        for index in 0..<(line.count - 1) {
            best = min(best, distance(point, toSegment: line[index], line[index + 1]))
        }
        return best
    }

    static func distance(_ point: CGPoint, toPolygon polygon: [CGPoint]) -> Double {
        if pointInPolygon(point, polygon: polygon) { return 0 }
        guard polygon.count >= 2 else {
            guard let only = polygon.first else { return .infinity }
            return hypot(point.x - only.x, point.y - only.y)
        }
        var best = Double.infinity
        for index in 0..<polygon.count {
            let next = polygon[(index + 1) % polygon.count]
            best = min(best, distance(point, toSegment: polygon[index], next))
        }
        return best
    }

    /// Some mapped holes have no fairway. This gives such a hole a strip of usual width along
    /// its mapped line, bends included. Nil when a mapped fairway already runs along the line,
    /// or the hole is too short to have one.
    static func missingFairway(along line: [CGPoint], mapped: [[CGPoint]]) -> [CGPoint]? {
        // Round off the corners of the line, then walk it in even steps.
        var smooth = line
        for _ in 0..<3 where smooth.count > 2 {
            var next = [smooth[0]]
            for (a, b) in zip(smooth, smooth.dropFirst()) {
                next.append(CGPoint(x: a.x * 0.75 + b.x * 0.25, y: a.y * 0.75 + b.y * 0.25))
                next.append(CGPoint(x: a.x * 0.25 + b.x * 0.75, y: a.y * 0.25 + b.y * 0.75))
            }
            next.append(smooth[smooth.count - 1])
            smooth = next
        }
        let step = 8.0
        var points: [CGPoint] = []
        var walked = 0.0, wanted = 0.0
        for (a, b) in zip(smooth, smooth.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            while length > 0, wanted <= walked + length {
                let t = (wanted - walked) / length
                points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                wanted += step
            }
            walked += length
        }
        let start = min(fairwayStartYards, walked * 0.35), end = walked - fairwayGapToPinYards
        guard end - start > 60 else { return nil }
        points = points.enumerated().filter { Double($0.offset) * step >= start && Double($0.offset) * step <= end }.map(\.element)

        let covered = points.filter { point in mapped.contains { distance(point, toPolygon: $0) < 10 } }.count
        guard Double(covered) < Double(points.count) * 0.25 else { return nil }

        var left: [CGPoint] = [], right: [CGPoint] = []
        for index in points.indices {
            let a = points[max(index - 1, 0)], b = points[min(index + 1, points.count - 1)]
            let length = max(hypot(b.x - a.x, b.y - a.y), 0.001)
            let normal = CGPoint(x: (b.y - a.y) / length, y: -(b.x - a.x) / length)
            // Rounded ends, and edges that swell a little like a mown one.
            let fromEnd = Double(min(index, points.count - 1 - index)) * step + 1
            let taper = min(fromEnd / 24, 1)
            let half = fairwayHalfWidthYards * (taper * (2 - taper)).squareRoot()
            let far = Double(index) * step
            let l = half * (1 + 0.12 * sin(far / 23)), r = half * (1 + 0.12 * sin(far / 31 + 2))
            left.append(CGPoint(x: points[index].x - normal.x * l, y: points[index].y - normal.y * l))
            right.append(CGPoint(x: points[index].x + normal.x * r, y: points[index].y + normal.y * r))
        }
        return left + right.reversed()
    }

    static func centroid(of polygon: [CGPoint]) -> CGPoint {
        guard !polygon.isEmpty else { return .zero }
        if polygon.count < 3 {
            let x = polygon.map(\.x).reduce(0, +) / CGFloat(polygon.count)
            let y = polygon.map(\.y).reduce(0, +) / CGFloat(polygon.count)
            return CGPoint(x: x, y: y)
        }
        var area = 0.0
        var cx = 0.0
        var cy = 0.0
        for index in 0..<polygon.count {
            let current = polygon[index]
            let next = polygon[(index + 1) % polygon.count]
            let cross = current.x * next.y - next.x * current.y
            area += cross
            cx += (current.x + next.x) * cross
            cy += (current.y + next.y) * cross
        }
        area *= 0.5
        if abs(area) < 1e-9 {
            let x = polygon.map(\.x).reduce(0, +) / CGFloat(polygon.count)
            let y = polygon.map(\.y).reduce(0, +) / CGFloat(polygon.count)
            return CGPoint(x: x, y: y)
        }
        return CGPoint(x: cx / (6 * area), y: cy / (6 * area))
    }

    /// Green polygon that contains the hole line's last point, otherwise the nearest green.
    static func green(forHoleEnd end: LatLon, greens: [[LatLon]]) -> [LatLon]? {
        guard !greens.isEmpty else { return nil }
        let projectedGreens = greens.map { polygon in
            polygon.map { project($0, origin: end) }
        }
        let origin = CGPoint.zero
        if let index = projectedGreens.firstIndex(where: { pointInPolygon(origin, polygon: $0) }) {
            return greens[index]
        }
        var bestIndex = 0
        var bestDistance = Double.infinity
        for (index, polygon) in projectedGreens.enumerated() {
            let distance = distance(origin, toPolygon: polygon)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return greens[bestIndex]
    }

    /// A green further than this from the end of a hole belongs to another hole.
    static let farthestGreenYards = 40.0
    static let plainGreenRadiusYards = 15.0

    /// The green to use for a hole: the mapped one, or a round one at the end of the hole when
    /// only that hole's green is missing from the map.
    static func greenOrStandIn(forHoleEnd end: LatLon, greens: [[LatLon]]) -> [LatLon]? {
        guard let nearest = green(forHoleEnd: end, greens: greens) else { return nil }
        let outline = nearest.map { project($0, origin: end) }
        if distance(.zero, toPolygon: outline) <= farthestGreenYards { return nearest }
        return (0..<24).map { index in
            let angle = Double(index) / 24 * 2 * .pi
            return unproject(
                CGPoint(x: cos(angle) * plainGreenRadiusYards, y: sin(angle) * plainGreenRadiusYards), origin: end
            )
        }
    }

    /// A hole line from tee to green. Some are mapped the other way around: they start on a
    /// green and end off it.
    static func teeFirst(_ line: [LatLon], greens: [[LatLon]]) -> [LatLon] {
        guard let start = line.first, let end = line.last else { return line }
        func isOnGreen(_ point: LatLon) -> Bool {
            greens.contains { green in pointInPolygon(.zero, polygon: green.map { project($0, origin: point) }) }
        }
        return isOnGreen(start) && !isOnGreen(end) ? line.reversed() : line
    }

    /// Pin node inside the green, otherwise the green centroid, in lat/lon.
    static func pin(in green: [LatLon], pins: [LatLon]) -> LatLon {
        guard let first = green.first else {
            return pins.first ?? LatLon(lat: 0, lon: 0)
        }
        let projectedGreen = green.map { project($0, origin: first) }
        if let pin = pins.first(where: { pointInPolygon(project($0, origin: first), polygon: projectedGreen) }) {
            return pin
        }
        let center = centroid(of: projectedGreen)
        return unproject(center, origin: first)
    }

    /// True when any polygon vertex is within `maxYards` of the hole line.
    static func polygonBelongsToHole(
        _ polygon: [LatLon],
        holeLine: [LatLon],
        tee: LatLon,
        maxYards: Double = assignmentYards
    ) -> Bool {
        guard !polygon.isEmpty, !holeLine.isEmpty else { return false }
        let line = holeLine.map { project($0, origin: tee) }
        return polygon.contains { vertex in
            distance(project(vertex, origin: tee), toPolyline: line) <= maxYards
        }
    }

    /// True when a wood comes near the hole line, including a wood the hole is cut through.
    static func woodsBorderHole(_ polygon: [LatLon], holeLine: [LatLon], tee: LatLon) -> Bool {
        if polygonBelongsToHole(polygon, holeLine: holeLine, tee: tee, maxYards: treeYards) { return true }
        let outline = polygon.map { project($0, origin: tee) }
        return holeLine.contains { distance(project($0, origin: tee), toPolygon: outline) <= treeYards }
    }

    static func isPlayable(holeNumbers: [Int], holesHaveGreens: [Bool]) -> Bool {
        guard holeNumbers.count == holesHaveGreens.count else { return false }
        guard holeNumbers.count == 9 || holeNumbers.count == 18 else { return false }
        guard holesHaveGreens.allSatisfy({ $0 }) else { return false }
        let sorted = holeNumbers.sorted()
        guard Set(sorted).count == sorted.count else { return false }
        for index in 1..<sorted.count {
            if sorted[index] != sorted[index - 1] + 1 { return false }
        }
        return true
    }

    static func unproject(_ point: CGPoint, origin: LatLon) -> LatLon {
        let lat0 = origin.lat * .pi / 180
        let yMeters = point.y * metersPerYard
        let xMeters = point.x * metersPerYard
        let lat = origin.lat + yMeters / metersPerDegreeLat
        let lonScale = cos(lat0) * metersPerDegreeLon
        let lon = lonScale == 0 ? origin.lon : origin.lon + xMeters / lonScale
        return LatLon(lat: lat, lon: lon)
    }
}
