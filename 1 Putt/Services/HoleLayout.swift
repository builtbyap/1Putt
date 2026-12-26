import CoreGraphics
import Foundation
import simd

/// Where the ball is lying.
nonisolated enum Lie: String, Sendable {
    case tee, fairway, firstCut, rough, bunker, green, water

    var title: String {
        switch self {
        case .firstCut: return "Rough (first cut)"
        default: return rawValue.capitalized
        }
    }

    /// Multiplier applied to the ball speed of a shot played from this lie.
    var ballSpeedFactor: Double {
        switch self {
        case .firstCut: return Self.firstCutSpeedFactor
        case .rough: return Self.roughSpeedFactor
        case .bunker: return Self.bunkerSpeedFactor
        default: return 1
        }
    }

    /// How far the ball rolls on this surface, relative to fairway.
    var rollFactor: Double {
        switch self {
        case .fairway, .tee: return 1.0
        case .green: return 0.8
        case .firstCut: return 0.7
        case .rough: return 0.4
        case .bunker: return 0.05
        case .water: return 0
        }
    }

    static let firstCutSpeedFactor = 0.96
    static let roughSpeedFactor = 0.92
    static let bunkerSpeedFactor = 0.85
}

extension HoleLayout {
    static let cutBandMeters = 1.5
}

/// A hole converted from its yard frame (tee at origin, +y toward the green) to the 3D
/// ground plane in meters: x is right, z is negative toward the green.
nonisolated struct HoleLayout: Sendable {
    typealias Point = SIMD2<Double>

    static let metersPerYard = 0.9144
    /// Balls further than this from the hole corridor, and outside every feature, are out of bounds.
    static let outOfBoundsMeters = 50.0
    /// How far to the side of the tee-pin box a hole's ground reaches before the padding.
    static let nearbyMeters = 60.0

    struct Area: Sendable {
        let kind: Feature.Kind
        let polygon: [CGPoint]
        let bounds: CGRect

        func contains(_ point: CGPoint) -> Bool {
            bounds.contains(point) && CourseGeometry.pointInPolygon(point, polygon: polygon)
        }
    }

    struct Tree: Equatable, Sendable {
        var position: Point
        /// Nil when only the position is known.
        var heightMeters: Double?
        /// Crown width, once the tree's kind is known. Nil uses the usual pine crown.
        var crownMeters: Double? = nil
    }

    let tee: Point
    let pin: Point
    /// Playing surfaces. `CGPoint.y` holds world z.
    let areas: [Area]
    let woods: [Area]
    let trees: [Tree]

    init(hole: Hole) {
        tee = Self.world(hole.tee)
        pin = Self.world(hole.pin)
        var areas: [Area] = []
        var woods: [Area] = []
        var trees: [Tree] = []
        for feature in hole.features {
            if feature.kind == .tree {
                trees.append(contentsOf: feature.polygon.map {
                    Tree(position: Self.world($0), heightMeters: feature.heightMeters)
                })
                continue
            }
            guard feature.polygon.count >= 3 else { continue }
            let polygon = feature.polygon.map { yard -> CGPoint in
                let point = Self.world(yard)
                return CGPoint(x: point.x, y: point.y)
            }
            let area = Area(kind: feature.kind, polygon: polygon, bounds: Self.bounds(of: polygon))
            if feature.kind == .woods { woods.append(area) } else { areas.append(area) }
        }
        self.areas = areas
        self.woods = woods
        self.trees = trees
    }

    static func world(_ yard: CGPoint) -> Point {
        Point(Double(yard.x) * metersPerYard, -Double(yard.y) * metersPerYard)
    }

    static func yards(_ point: Point) -> CGPoint {
        CGPoint(x: point.x / metersPerYard, y: -point.y / metersPerYard)
    }

    /// Hazards win over the grass they are drawn on. Fairway follows the paint-map weight,
    /// and the 1.5 m collar outside a fairway or green is first cut.
    func lie(at point: Point) -> Lie {
        let location = CGPoint(x: point.x, y: point.y)
        let order: [(Feature.Kind, Lie)] = [
            (.water, .water), (.bunker, .bunker), (.green, .green), (.tee, .tee)
        ]
        for (kind, lie) in order where areas.contains(where: { $0.kind == kind && $0.contains(location) }) {
            return lie
        }
        if fairwayWeight(at: point) > 0.5 { return .fairway }
        if firstCutWeight(at: point) > 0.5 { return .firstCut }
        return .rough
    }

    /// 1 on the fairway and the tee, falling to 0 over 1.5 m outside the fairway.
    func fairwayWeight(at point: Point) -> Double {
        let location = CGPoint(x: point.x, y: point.y)
        if areas.contains(where: { ($0.kind == .fairway || $0.kind == .tee) && $0.contains(location) }) {
            return 1
        }
        let away = distance(location, to: [.fairway])
        return max(0, 1 - away / Self.cutBandMeters)
    }

    /// 1 in the 1.5 m collar just outside a fairway or green, and 0 on those surfaces.
    func firstCutWeight(at point: Point) -> Double {
        let location = CGPoint(x: point.x, y: point.y)
        let blocked: [Feature.Kind] = [.fairway, .tee, .green, .bunker, .water]
        if areas.contains(where: { blocked.contains($0.kind) && $0.contains(location) }) { return 0 }
        let away = min(distance(location, to: [.fairway]), distance(location, to: [.green]))
        return away < Self.cutBandMeters ? 1 : 0
    }

    /// How far inside the fairway, from 0 at the edge to 1 once 1.5 m in. Tees stay at 0 so they are unstriped.
    func stripeFade(at point: Point) -> Double {
        let location = CGPoint(x: point.x, y: point.y)
        guard areas.contains(where: { $0.kind == .fairway && $0.contains(location) }) else { return 0 }
        return min(1, distanceToEdge(location, kinds: [.fairway]) / Self.cutBandMeters)
    }

    /// Tee, the fairway's middle, then the pin. Stripes follow the nearest segment, so a dogleg turns.
    func mowingLine() -> [Point] {
        var line = [tee]
        for center in fairwayCenterline(carryYards: 400) {
            let point = Self.world(center)
            if simd_distance(line[line.count - 1], point) > 1 { line.append(point) }
        }
        if simd_distance(line[line.count - 1], pin) > 1 { line.append(pin) }
        return line
    }

    /// Direction of the nearest segment of `mowingLine`, in world x/z.
    func mowingDirection(at point: Point) -> Point {
        let line = mowingLine()
        guard line.count >= 2 else {
            let delta = pin - tee
            let length = simd_length(delta)
            return length > 1e-6 ? delta / length : Point(0, -1)
        }
        var best = Double.infinity
        var direction = line[1] - line[0]
        for index in 0..<(line.count - 1) {
            let a = line[index], b = line[index + 1]
            let gap = CourseGeometry.distance(
                CGPoint(x: point.x, y: point.y),
                toSegment: CGPoint(x: a.x, y: a.y),
                CGPoint(x: b.x, y: b.y)
            )
            if gap < best {
                best = gap
                direction = b - a
            }
        }
        let length = simd_length(direction)
        return length > 1e-6 ? direction / length : Point(0, -1)
    }

    private func distance(_ location: CGPoint, to kinds: [Feature.Kind]) -> Double {
        var best = Double.infinity
        for area in areas where kinds.contains(area.kind) {
            best = min(best, CourseGeometry.distance(location, toPolygon: area.polygon))
        }
        return best
    }

    private func distanceToEdge(_ location: CGPoint, kinds: [Feature.Kind]) -> Double {
        distance(location, to: kinds)
    }

    func isOutOfBounds(_ point: Point) -> Bool {
        let location = CGPoint(x: point.x, y: point.y)
        if areas.contains(where: { $0.contains(location) }) { return false }
        return corridorDistance(point) > Self.outOfBoundsMeters
    }

    /// Distance to the tee-pin line or the nearest fairway, tee or green. The grass is
    /// included so the bend of a dogleg stays in play.
    func corridorDistance(_ point: Point) -> Double {
        let location = CGPoint(x: point.x, y: point.y)
        var best = CourseGeometry.distance(
            location,
            toSegment: CGPoint(x: tee.x, y: tee.y),
            CGPoint(x: pin.x, y: pin.y)
        )
        for area in areas where area.kind == .fairway || area.kind == .tee || area.kind == .green {
            best = min(best, CourseGeometry.distance(location, toPolygon: area.polygon))
        }
        return best
    }

    /// The hole itself with everything mapped close to it, in world x/z. Fairways and rough
    /// that carry on into neighboring holes are cut off.
    var holeBounds: CGRect {
        let corners = CGRect(
            x: min(tee.x, pin.x), y: min(tee.y, pin.y),
            width: abs(tee.x - pin.x), height: abs(tee.y - pin.y)
        )
        let nearby = corners.insetBy(dx: -Self.nearbyMeters, dy: -Self.nearbyMeters)
        return areas.reduce(corners) { result, area in
            let part = area.bounds.intersection(nearby)
            return part.isNull ? result : result.union(part)
        }
    }

    /// Middle of this hole's fairway, about `carryYards` from the tee. Neighboring fairways
    /// stay out: the corridor is the fairway that reaches this green, walked back toward the tee.
    func fairwayAimPoint(carryYards: Double) -> Point? {
        let centers = fairwayCenterline(carryYards: carryYards)
        guard let first = centers.first else { return nil }
        let pinYards = simd_distance(tee, pin) / Self.metersPerYard
        let wanted = min(max(carryYards, 40), max(pinYards - 25, 40))
        let chosen = centers.min { a, b in
            abs(yardDistance(a) - wanted) < abs(yardDistance(b) - wanted)
        } ?? first
        // A fairway that starts past the drive is still the place to aim.
        let point = yardDistance(first) > wanted ? first : chosen
        return Self.world(point)
    }

    /// Heading of `target` seen from `origin`: 0 points at -z, positive turns right.
    static func heading(from origin: Point, to target: Point) -> Double {
        let delta = target - origin
        guard simd_length(delta) > 1e-6 else { return 0 }
        return atan2(delta.x, -delta.y)
    }

    static func direction(heading: Double) -> Point {
        Point(sin(heading), -cos(heading))
    }

    private struct FairwayPatch {
        var polygon: [CGPoint]
        var teeDistance: Double
        var pinDistance: Double
        /// Yards from the tee, along the line to the pin.
        var near: Double
        var far: Double
    }

    /// Fairway midpoints in the yard frame, from the tee toward the green.
    /// The walk starts beside the pin and follows that span back, so a side lobe
    /// that never reaches the green is left out.
    private func fairwayCenterline(carryYards: Double) -> [CGPoint] {
        let teeYard = Self.yards(tee)
        let pinYard = Self.yards(pin)
        let axisX = Double(pinYard.x - teeYard.x)
        let axisY = Double(pinYard.y - teeYard.y)
        let length = hypot(axisX, axisY)
        guard length > 40 else { return [] }
        let forward = CGPoint(x: axisX / length, y: axisY / length)
        let side = CGPoint(x: -forward.y, y: forward.x)
        let corridor = playingCorridor(
            fairwayPatches(tee: teeYard, pin: pinYard, forward: forward),
            carryYards: carryYards
        )
        guard !corridor.isEmpty else { return [] }

        func point(station: Double, lateral: Double) -> CGPoint {
            CGPoint(
                x: teeYard.x + forward.x * station + side.x * lateral,
                y: teeYard.y + forward.y * station + side.y * lateral
            )
        }

        var startStation: Double?
        var startLateral: Double?
        var bestPinGap = Double.infinity
        var station = length - 18
        let earliest = max(16, length - 70)
        while station >= earliest {
            for span in fairwaySpans(corridor, tee: teeYard, forward: forward, side: side, station: station) {
                let mid = (span.low + span.high) / 2
                let spot = point(station: station, lateral: mid)
                let gap = hypot(spot.x - pinYard.x, spot.y - pinYard.y)
                if gap < bestPinGap {
                    bestPinGap = gap
                    startStation = station
                    startLateral = mid
                }
            }
            station -= 8
        }
        if startStation == nil {
            station = length - 18
            while station >= 16 {
                let spans = fairwaySpans(corridor, tee: teeYard, forward: forward, side: side, station: station)
                if let span = spans.min(by: {
                    abs(($0.low + $0.high) / 2) < abs(($1.low + $1.high) / 2)
                }) {
                    startStation = station
                    startLateral = (span.low + span.high) / 2
                    break
                }
                station -= 8
            }
        }
        guard var station = startStation, var previous = startLateral else { return [] }

        var centers = [point(station: station, lateral: previous)]
        station -= 8
        while station >= 16 {
            let spans = fairwaySpans(corridor, tee: teeYard, forward: forward, side: side, station: station)
            if let span = spans.min(by: {
                abs(($0.low + $0.high) / 2 - previous) < abs(($1.low + $1.high) / 2 - previous)
            }) {
                previous = (span.low + span.high) / 2
                centers.append(point(station: station, lateral: previous))
            }
            station -= 8
        }
        return centers.reversed()
    }

    private func fairwayPatches(tee: CGPoint, pin: CGPoint, forward: CGPoint) -> [FairwayPatch] {
        areas.compactMap { area in
            guard area.kind == .fairway, area.polygon.count >= 3 else { return nil }
            let polygon = area.polygon.map { Self.yards(Point(Double($0.x), Double($0.y))) }
            let progress = polygon.map {
                Double($0.x - tee.x) * forward.x + Double($0.y - tee.y) * forward.y
            }
            return FairwayPatch(
                polygon: polygon,
                teeDistance: CourseGeometry.distance(tee, toPolygon: polygon),
                pinDistance: CourseGeometry.distance(pin, toPolygon: polygon),
                near: progress.min() ?? 0,
                far: progress.max() ?? 0
            )
        }
    }

    /// The fairway that finishes nearest this pin, plus any fairway behind it that a drive still needs.
    private func playingCorridor(_ patches: [FairwayPatch], carryYards: Double) -> [[CGPoint]] {
        guard let bestPin = patches.map(\.pinDistance).min() else { return [] }
        let candidates = patches.indices.filter { patches[$0].pinDistance <= bestPin + 30 }
        guard var current = candidates.min(by: { left, right in
            if patches[left].teeDistance != patches[right].teeDistance {
                return patches[left].teeDistance < patches[right].teeDistance
            }
            return patches[left].pinDistance < patches[right].pinDistance
        }) else { return [] }

        var chain = [current]
        var used: Set<Int> = [current]
        for _ in 0..<6 {
            guard patches[current].teeDistance > carryYards else { break }
            let feeders = patches.indices.filter { index in
                guard !used.contains(index) else { return false }
                let feeder = patches[index]
                let green = patches[current]
                guard feeder.teeDistance <= green.teeDistance - 15 else { return false }
                guard feeder.far <= green.near + 45 else { return false }
                return fairwayGap(feeder.polygon, green.polygon) <= 75
            }
            guard let next = feeders.min(by: { left, right in
                let leftGap = fairwayGap(patches[left].polygon, patches[current].polygon)
                let rightGap = fairwayGap(patches[right].polygon, patches[current].polygon)
                if leftGap != rightGap { return leftGap < rightGap }
                return patches[left].teeDistance < patches[right].teeDistance
            }) else { break }
            chain.insert(next, at: 0)
            used.insert(next)
            current = next
        }
        return chain.map { patches[$0].polygon }
    }

    private func fairwayGap(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
        var best = Double.infinity
        for point in a { best = min(best, CourseGeometry.distance(point, toPolygon: b)) }
        for point in b { best = min(best, CourseGeometry.distance(point, toPolygon: a)) }
        return best
    }

    /// Fairway spans where a line across the hole cuts the playing corridor.
    private func fairwaySpans(
        _ polygons: [[CGPoint]],
        tee: CGPoint,
        forward: CGPoint,
        side: CGPoint,
        station: Double
    ) -> [(low: Double, high: Double)] {
        let origin = CGPoint(x: tee.x + forward.x * station, y: tee.y + forward.y * station)
        var cuts: [Double] = []
        for polygon in polygons where polygon.count >= 3 {
            for index in polygon.indices {
                let a = polygon[index]
                let b = polygon[(index + 1) % polygon.count]
                let start = Double(a.x - origin.x) * forward.x + Double(a.y - origin.y) * forward.y
                let end = Double(b.x - origin.x) * forward.x + Double(b.y - origin.y) * forward.y
                if (start > 0 && end > 0) || (start < 0 && end < 0) || start == end { continue }
                let share = start / (start - end)
                let hit = CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share)
                cuts.append(Double(hit.x - origin.x) * side.x + Double(hit.y - origin.y) * side.y)
            }
        }
        cuts.sort()
        var spans: [(low: Double, high: Double)] = []
        var index = 0
        while index + 1 < cuts.count {
            let low = cuts[index]
            let high = cuts[index + 1]
            if high - low >= 1 {
                let mid = (low + high) / 2
                let sample = CGPoint(x: origin.x + side.x * mid, y: origin.y + side.y * mid)
                if polygons.contains(where: { CourseGeometry.pointInPolygon(sample, polygon: $0) }) {
                    if let last = spans.last, low <= last.high + 1 {
                        spans[spans.count - 1].high = max(last.high, high)
                    } else {
                        spans.append((low, high))
                    }
                }
            }
            index += 1
        }
        return spans
    }

    private func yardDistance(_ yard: CGPoint) -> Double {
        let point = Self.world(yard)
        return simd_distance(tee, point) / Self.metersPerYard
    }

    private static func bounds(of polygon: [CGPoint]) -> CGRect {
        let xs = polygon.map(\.x), ys = polygon.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
