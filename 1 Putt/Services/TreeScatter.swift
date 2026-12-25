import CoreGraphics
import Foundation
import simd

/// Small deterministic generator, so a hole's trees are the same every time it is built.
nonisolated struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// Stable across launches, unlike `Hasher`.
    init(text: String) {
        state = text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

nonisolated enum TreeScatter {
    static let squareMetersPerTree = 60.0
    static let maxTrees = 1500
    /// Scattered trees stay this far from the tee, the pin and the mown areas.
    static let clearanceMeters = 4.0
    /// The range's pines are 1.6 to 3.4 yards per model unit, on a model 7.14 units tall.
    static let heightRange = 1.6 * 7.14 * HoleLayout.metersPerYard...3.4 * 7.14 * HoleLayout.metersPerYard
    static let usualHeightMeters = 16.0

    /// Crown width. Tall pines are slimmer than the model, so they don't close over the fairway.
    static func crownMeters(height: Double) -> Double { min(height * 0.9, 4 + height * 0.35) }

    /// Mapped trees first, then trees scattered inside the woods, all within `bounds`. Trees of
    /// unknown height get one of the range's sizes.
    static func trees(layout: HoleLayout, bounds: CGRect, seed: String) -> [HoleLayout.Tree] {
        var random = SeededRandom(text: seed)
        var sizes = SeededRandom(text: seed + "-size")
        return positions(layout: layout, bounds: bounds, random: &random).map { tree in
            HoleLayout.Tree(
                position: tree.position,
                heightMeters: tree.heightMeters ?? Double.random(in: heightRange, using: &sizes)
            )
        }
    }

    private static func positions(layout: HoleLayout, bounds: CGRect, random: inout SeededRandom) -> [HoleLayout.Tree] {
        let mapped = layout.trees.filter { bounds.contains(CGPoint(x: $0.position.x, y: $0.position.y)) }.prefix(maxTrees)
        var result = Array(mapped)
        let room = maxTrees - result.count
        guard room > 0, !layout.woods.isEmpty else { return result }

        // One jittered tree per grid cell. If that overshoots the cap, keep a random subset
        // so the woods thin out evenly.
        let cell = squareMetersPerTree.squareRoot()
        let kept: Set<Feature.Kind> = [.fairway, .green, .tee, .bunker, .water]
        let clearings = layout.areas.filter { kept.contains($0.kind) }
        var scattered: [HoleLayout.Point] = []
        var z = Double(bounds.minY)
        while z < Double(bounds.maxY) {
            var x = Double(bounds.minX)
            while x < Double(bounds.maxX) {
                let point = HoleLayout.Point(
                    x + Double.random(in: 0..<1, using: &random) * cell,
                    z + Double.random(in: 0..<1, using: &random) * cell
                )
                let location = CGPoint(x: point.x, y: point.y)
                if bounds.contains(location),
                   layout.woods.contains(where: { $0.contains(location) }),
                   simd_distance(point, layout.tee) > clearanceMeters * 2,
                   simd_distance(point, layout.pin) > clearanceMeters * 2,
                   !clearings.contains(where: { isNear(location, area: $0) }) {
                    scattered.append(point)
                }
                x += cell
            }
            z += cell
        }
        if scattered.count > room {
            scattered.shuffle(using: &random)
            scattered.removeLast(scattered.count - room)
        }
        result.append(contentsOf: scattered.map { HoleLayout.Tree(position: $0) })
        return result
    }

    private static func isNear(_ point: CGPoint, area: HoleLayout.Area) -> Bool {
        area.bounds.insetBy(dx: -clearanceMeters, dy: -clearanceMeters).contains(point)
            && CourseGeometry.distance(point, toPolygon: area.polygon) < clearanceMeters
    }
}
