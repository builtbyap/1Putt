import Foundation
import simd

/// What the simulator needs from a launch monitor shot.
nonisolated struct ShotInput: Equatable, Sendable {
    var ballMph: Double
    var launchDeg: Double
    /// Positive is right of the aim line.
    var directionDeg: Double = 0
    /// Nil when the monitor didn't measure spin.
    var spinRpm: Double?
    /// Positive curves the ball right.
    var spinAxisDeg: Double = 0
}

nonisolated struct TrajectoryPoint: Equatable, Sendable {
    var time: Double
    /// Meters: x right, y up, z negative toward the green.
    var position: SIMD3<Double>
}

nonisolated struct FlightResult: Equatable, Sendable {
    /// Flight and roll, in time order.
    var points: [TrajectoryPoint]
    var landingTime: Double
    var landing: SIMD3<Double>
    var rest: SIMD3<Double>
    var carryMeters: Double
    var totalMeters: Double
    var apexMeters: Double
    var descentDeg: Double
    var spinRpm: Double
    /// Lie at the rest point.
    var lie: Lie

    var duration: Double { points.last?.time ?? 0 }
    var restPoint: HoleLayout.Point { .init(rest.x, rest.z) }
    var carryYards: Double { carryMeters / HoleLayout.metersPerYard }
    var totalYards: Double { totalMeters / HoleLayout.metersPerYard }
    var apexYards: Double { apexMeters / HoleLayout.metersPerYard }

    func position(at time: Double) -> SIMD3<Double> {
        guard let first = points.first, let last = points.last else { return .zero }
        if time <= first.time { return first.position }
        if time >= last.time { return last.position }
        var low = 0
        var high = points.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if points[middle].time <= time { low = middle } else { high = middle }
        }
        let a = points[low], b = points[high]
        let span = b.time - a.time
        return span > 0 ? a.position + (b.position - a.position) * ((time - a.time) / span) : b.position
    }
}

nonisolated enum BallFlightSimulator {
    static let gravity = 9.81
    static let ballMass = 0.04593
    static let ballRadius = 0.04267 / 2
    static let airDensity = 1.225
    static let timeStep = 1.0 / 200.0
    static let maxFlightSeconds = 20.0

    /// Cd = dragBase + dragPerSpin * S, where S = radius * omega / speed.
    static let dragBase = 0.22
    static let dragPerSpin = 0.2
    /// Cl = min(liftMax, liftPerSpin * S).
    static let liftPerSpin = 1.2
    static let liftMax = 0.35

    /// Roll before the surface and descent factors: rollBase + rollPerCarry * carry, in meters.
    static let rollBase = 3.0
    static let rollPerCarry = 0.1
    /// A chip can't roll further than this share of its carry on fairway.
    static let rollMaxCarryShare = 0.6

    /// A topped ball that never gets airborne (under 1 m of carry) skids to a stop at this rate.
    static let toppedDeceleration = 5.0
    static let toppedMaxRoll = 40.0

    /// A ball played from a bunker clears the sand face until it is this far above its lie.
    static let bunkerEscapeMeters = 2.5
    /// Sand steeper than this lets the ball trickle down to the floor.
    static let sandHoldsSlope = 0.06

    static let metersPerSecondPerMph = 0.44704

    /// Placeholder used only when the monitor sends no spin. Tune it here.
    static func estimatedSpinRpm(ballMph: Double, launchDeg: Double) -> Double {
        min(max(60 * ballMph + 40 * launchDeg, 1500), 9000)
    }

    /// Steep landings stop sooner: 1.2 for a flat landing down to 0.1 from 61 degrees up.
    static func descentFactor(_ degrees: Double) -> Double {
        min(max((65 - degrees) / 35, 0.1), 1.2)
    }

    static func rollMeters(carryMeters: Double, descentDeg: Double) -> Double {
        min(rollBase + rollPerCarry * carryMeters, rollMaxCarryShare * carryMeters) * descentFactor(descentDeg)
    }

    /// A ball that stops on a bunker's face runs down to the floor.
    private static func settle(
        from point: SIMD2<Double>, time: Double,
        ground: (Double, Double) -> Double, lieAt: (HoleLayout.Point) -> Lie
    ) -> [TrajectoryPoint] {
        var point = point, time = time
        var path: [TrajectoryPoint] = []
        // Measured wider than a step, so a ball just over the edge feels the face below it.
        let step = 0.1, reach = 0.3
        for _ in 0..<80 {
            let slope = SIMD2(
                ground(point.x + reach, point.y) - ground(point.x - reach, point.y),
                ground(point.x, point.y + reach) - ground(point.x, point.y - reach)
            ) / (2 * reach)
            let steepness = simd_length(slope)
            guard steepness > sandHoldsSlope else { break }
            let next = point - slope / steepness * step
            guard lieAt(next) == .bunker, ground(next.x, next.y) < ground(point.x, point.y) else { break }
            point = next
            time += step / 1.5
            path.append(TrajectoryPoint(time: time, position: SIMD3(point.x, ground(point.x, point.y), point.y)))
        }
        return path
    }

    /// `aimHeading` is in radians: 0 points at -z, positive turns right.
    static func simulate(
        _ shot: ShotInput,
        from origin: HoleLayout.Point,
        aimHeading: Double,
        terrain: TerrainProvider = FlatTerrain(),
        lieAt: (HoleLayout.Point) -> Lie
    ) -> FlightResult {
        func ground(_ x: Double, _ z: Double) -> Double {
            Double(terrain.height(atX: Float(x), z: Float(z)))
        }

        let heading = aimHeading + shot.directionDeg * .pi / 180
        let forward = HoleLayout.direction(heading: heading)
        let launch = shot.launchDeg * .pi / 180
        let speed = shot.ballMph * metersPerSecondPerMph
        let spinRpm = shot.spinRpm ?? estimatedSpinRpm(ballMph: shot.ballMph, launchDeg: shot.launchDeg)
        let omega = spinRpm * 2 * .pi / 60

        // Pure backspin turns about the axis pointing right of the shot, so
        // axis x velocity is up. A positive spin axis tilts that lift to the right.
        let right = SIMD3(-forward.y, 0, forward.x)
        let tilt = shot.spinAxisDeg * .pi / 180
        let spinAxis = right * cos(tilt) - SIMD3(0, 1, 0) * sin(tilt)

        let aero = 0.5 * airDensity * .pi * ballRadius * ballRadius / ballMass
        func acceleration(_ velocity: SIMD3<Double>) -> SIMD3<Double> {
            let speed = simd_length(velocity)
            guard speed > 1e-6 else { return SIMD3(0, -gravity, 0) }
            let spinFactor = ballRadius * omega / speed
            let drag = dragBase + dragPerSpin * spinFactor
            let lift = min(liftMax, liftPerSpin * spinFactor)
            return SIMD3(0, -gravity, 0)
                - velocity * (aero * drag * speed)
                + simd_cross(spinAxis, velocity) * (aero * lift * speed)
        }

        let start = SIMD3(origin.x, ground(origin.x, origin.y), origin.y)
        var position = start
        var velocity = SIMD3(
            forward.x * speed * cos(launch),
            speed * sin(launch),
            forward.y * speed * cos(launch)
        )
        var time = 0.0
        var apex = 0.0
        var points = [TrajectoryPoint(time: 0, position: start)]
        let startsInBunker = lieAt(origin) == .bunker

        while time < maxFlightSeconds {
            let middle = velocity + acceleration(velocity) * (timeStep / 2)
            let next = position + middle * timeStep
            velocity += acceleration(middle) * timeStep
            let clearance = next.y - ground(next.x, next.z)
            // Out of a bunker the club digs the ball out, so the face doesn't stop it on the way up.
            let escaping = startsInBunker && velocity.y > 0 && next.y < start.y + bunkerEscapeMeters
            if clearance <= 0, !escaping {
                // Land exactly on the ground between the two steps.
                let before = position.y - ground(position.x, position.z)
                let fraction = before > 0 ? before / (before - clearance) : 0
                position += (next - position) * fraction
                position.y = ground(position.x, position.z)
                time += timeStep * fraction
                break
            }
            position = next
            time += timeStep
            apex = max(apex, position.y - start.y)
            points.append(TrajectoryPoint(time: time, position: position))
        }

        let landing = position
        let landingTime = time
        points.append(TrajectoryPoint(time: time, position: landing))
        let carry = simd_length(SIMD2(landing.x - start.x, landing.z - start.z))
        let flat = SIMD2(velocity.x, velocity.z)
        let flatSpeed = simd_length(flat)
        let descent = atan2(-velocity.y, flatSpeed) * 180 / .pi

        // The roll budget is spent faster on slow surfaces, so a ball that runs from
        // fairway into a bunker or water stops there.
        let direction = flatSpeed > 1e-6 ? flat / flatSpeed : forward
        var budget = carry < 1
            ? min(flatSpeed * flatSpeed / (2 * toppedDeceleration), toppedMaxRoll)
            : rollMeters(carryMeters: carry, descentDeg: descent)
        var ground2D = SIMD2(landing.x, landing.z)
        var rolled = 0.0
        let step = 0.1
        var path: [(distance: Double, point: SIMD2<Double>)] = []
        while budget > 0 {
            let factor = lieAt(ground2D).rollFactor
            guard factor > 0 else { break }
            let distance = min(step, budget * factor)
            ground2D += direction * distance
            rolled += distance
            budget -= distance / factor
            path.append((distance: rolled, point: ground2D))
            if distance < step { break }
        }

        if rolled > 0 {
            // Constant deceleration from a share of the landing speed.
            let rollTime = min(max(2 * rolled / max(flatSpeed * 0.5, 0.5), 0.3), 6)
            for item in path {
                let progress = 1 - (max(0, 1 - item.distance / rolled)).squareRoot()
                points.append(TrajectoryPoint(
                    time: landingTime + rollTime * progress,
                    position: SIMD3(item.point.x, ground(item.point.x, item.point.y), item.point.y)
                ))
            }
        }

        if lieAt(ground2D) == .bunker {
            points += settle(from: ground2D, time: points.last?.time ?? landingTime, ground: ground, lieAt: lieAt)
        }

        let rest = points.last?.position ?? landing
        return FlightResult(
            points: points,
            landingTime: landingTime,
            landing: landing,
            rest: rest,
            carryMeters: carry,
            totalMeters: simd_length(SIMD2(rest.x - start.x, rest.z - start.z)),
            apexMeters: apex,
            descentDeg: descent,
            spinRpm: spinRpm,
            lie: lieAt(SIMD2(rest.x, rest.z))
        )
    }
}
