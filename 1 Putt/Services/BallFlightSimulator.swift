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

    /// Fairway grass returns this share of the speed into the ground, and keeps this share along it.
    static let fairwayRestitution = 0.42
    static let fairwaySpeedRetain = 0.72
    /// A rebound slower than this, in m/s, stays down and rolls. About a 6 cm hop.
    static let bounceRollSpeed = 1.1
    static let maxBounces = 5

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

    /// Up from the ground at this point. Flat ground returns straight up.
    private static func groundNormal(
        atX x: Double, z: Double, ground: (Double, Double) -> Double
    ) -> SIMD3<Double> {
        let reach = 0.3
        let slopeX = (ground(x + reach, z) - ground(x - reach, z)) / (2 * reach)
        let slopeZ = (ground(x, z + reach) - ground(x, z - reach)) / (2 * reach)
        return simd_normalize(SIMD3(-slopeX, 1, -slopeZ))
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
        let landingFlat = SIMD2(velocity.x, velocity.z)
        let landingSpeed = simd_length(landingFlat)
        let descent = atan2(-velocity.y, landingSpeed) * 180 / .pi

        // Fairway and tee grass send the ball back up. It bounces until the hop is small,
        // then the roll below takes over. Other surfaces check on the first landing.
        let landingLie = lieAt(SIMD2(landing.x, landing.z))
        if carry >= 1, landingLie == .fairway || landingLie == .tee {
            var bounces = 0
            while bounces < maxBounces, time < landingTime + 8 {
                let lie = lieAt(SIMD2(position.x, position.z))
                guard lie == .fairway || lie == .tee else { break }
                let normal = groundNormal(atX: position.x, z: position.z, ground: ground)
                let closing = simd_dot(velocity, normal)
                guard closing < -0.4 else { break }
                let intoGround = normal * closing
                let alongGround = velocity - intoGround
                let bounced = alongGround * fairwaySpeedRetain - intoGround * fairwayRestitution
                guard simd_dot(bounced, normal) > bounceRollSpeed else { break }
                velocity = bounced
                position.y = ground(position.x, position.z) + 0.002
                bounces += 1

                var landedAgain = false
                while time < landingTime + 8 {
                    let middle = velocity + acceleration(velocity) * (timeStep / 2)
                    let next = position + middle * timeStep
                    velocity += acceleration(middle) * timeStep
                    let clearance = next.y - ground(next.x, next.z)
                    if clearance <= 0 {
                        let before = position.y - ground(position.x, position.z)
                        let fraction = before > 0 ? before / (before - clearance) : 0
                        position += (next - position) * fraction
                        position.y = ground(position.x, position.z)
                        time += timeStep * fraction
                        points.append(TrajectoryPoint(time: time, position: position))
                        landedAgain = true
                        break
                    }
                    position = next
                    time += timeStep
                    points.append(TrajectoryPoint(time: time, position: position))
                }
                if !landedAgain { break }
            }
        }

        // The roll budget is spent faster on slow surfaces, so a ball that runs from
        // fairway into a bunker or water stops there.
        let flat = SIMD2(velocity.x, velocity.z)
        let flatSpeed = simd_length(flat)
        let direction = flatSpeed > 1e-6 ? flat / flatSpeed : forward
        var budget = carry < 1
            ? min(landingSpeed * landingSpeed / (2 * toppedDeceleration), toppedMaxRoll)
            : rollMeters(carryMeters: carry, descentDeg: descent)
        var ground2D = SIMD2(position.x, position.z)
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

        let rollStart = points.last?.time ?? landingTime
        if rolled > 0 {
            // Constant deceleration from a share of the speed when the roll starts.
            let rollTime = min(max(2 * rolled / max(flatSpeed * 0.5, 0.5), 0.3), 6)
            for item in path {
                let progress = 1 - (max(0, 1 - item.distance / rolled)).squareRoot()
                points.append(TrajectoryPoint(
                    time: rollStart + rollTime * progress,
                    position: SIMD3(item.point.x, ground(item.point.x, item.point.y), item.point.y)
                ))
            }
        }

        if lieAt(ground2D) == .bunker {
            points += settle(from: ground2D, time: points.last?.time ?? rollStart, ground: ground, lieAt: lieAt)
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
