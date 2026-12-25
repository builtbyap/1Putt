import Foundation
import simd

/// What happened to a shot once it came to rest.
nonisolated struct ShotOutcome: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case inPlay
        case water
        case outOfBounds
        case onGreen(putts: Int)
    }

    var kind: Kind
    /// Where the next shot is played from.
    var ball: HoleLayout.Point
    var lie: Lie
    var penaltyStrokes: Int

    var putts: Int {
        if case .onGreen(let putts) = kind { return putts }
        return 0
    }
}

nonisolated struct HoleScore: Equatable, Identifiable, Sendable {
    var number: Int
    /// Zero when OpenStreetMap has no par for the hole.
    var par: Int
    var shots = 0
    var penalties = 0
    var putts = 0

    var id: Int { number }
    var strokes: Int { shots + penalties + putts }
    var versusPar: Int? { par > 0 ? strokes - par : nil }

    static func label(versusPar: Int?) -> String {
        guard let versusPar else { return "–" }
        if versusPar == 0 { return "E" }
        return versusPar > 0 ? "+\(versusPar)" : "\(versusPar)"
    }
}

nonisolated enum RoundRules {
    /// Shots from this distance or closer are played in chipping mode.
    static let chippingYards = 60.0

    /// Rounded like the yardage on screen, so a shot that reads "60" counts.
    static func isChip(yards: Double) -> Bool { yards.rounded() <= chippingYards }

    static func resolve(
        _ flight: FlightResult,
        from previous: HoleLayout.Point,
        previousLie: Lie,
        layout: HoleLayout
    ) -> ShotOutcome {
        let rest = flight.restPoint
        if flight.lie == .water {
            let track = flight.points.map { HoleLayout.Point($0.position.x, $0.position.z) }
            let drop = waterDrop(track: track, previous: previous, layout: layout)
            return ShotOutcome(kind: .water, ball: drop, lie: layout.lie(at: drop), penaltyStrokes: 1)
        }
        if layout.isOutOfBounds(rest) {
            return ShotOutcome(kind: .outOfBounds, ball: previous, lie: previousLie, penaltyStrokes: 1)
        }
        if flight.lie == .green {
            let putts = PuttingRules.putts(distanceMeters: simd_distance(rest, layout.pin))
            return ShotOutcome(kind: .onGreen(putts: putts), ball: rest, lie: .green, penaltyStrokes: 0)
        }
        return ShotOutcome(kind: .inPlay, ball: rest, lie: flight.lie, penaltyStrokes: 0)
    }

    /// Drops beside the point where the ball last crossed into the water, never closer to
    /// the pin than that point. Falls back to the previous position if nothing nearby is dry.
    static func waterDrop(
        track: [HoleLayout.Point],
        previous: HoleLayout.Point,
        layout: HoleLayout
    ) -> HoleLayout.Point {
        let crossing = waterCrossing(track: track, layout: layout) ?? previous
        let limit = simd_distance(crossing, layout.pin) - 1e-6
        for radius in stride(from: 1.0, through: 30.0, by: 1.0) {
            var best: (point: HoleLayout.Point, distance: Double)?
            for step in 0..<24 {
                let candidate = crossing + HoleLayout.direction(heading: Double(step) * .pi / 12) * radius
                guard simd_distance(candidate, layout.pin) >= limit,
                      layout.lie(at: candidate) != .water,
                      !layout.isOutOfBounds(candidate) else { continue }
                let distance = simd_distance(candidate, previous)
                if best == nil || distance < best!.distance { best = (candidate, distance) }
            }
            if let best { return best.point }
        }
        return previous
    }

    /// Last place the ground track goes from dry land into water.
    static func waterCrossing(track: [HoleLayout.Point], layout: HoleLayout) -> HoleLayout.Point? {
        var index = track.count - 1
        while index > 0 {
            if layout.lie(at: track[index]) == .water, layout.lie(at: track[index - 1]) != .water {
                var dry = track[index - 1]
                var wet = track[index]
                for _ in 0..<20 {
                    let middle = (dry + wet) / 2
                    if layout.lie(at: middle) == .water { wet = middle } else { dry = middle }
                }
                return dry
            }
            index -= 1
        }
        return track.first
    }

    /// Round score against par, over the holes that have a par.
    static func versusPar(_ scores: [HoleScore]) -> Int {
        scores.compactMap(\.versusPar).reduce(0, +)
    }
}
