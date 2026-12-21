import Foundation

/// Golf ball flight with gravity, drag and spin lift, integrated until the ball lands.
/// Drag and lift coefficients are fitted to PGA Tour TrackMan averages (driver through
/// pitching wedge), which the model matches to within about 3% carry (driver about 5% short).
enum BallFlightModel {
    struct Result {
        let carryYards: Double
        let apexYards: Double
        /// Positive is right of target.
        let offlineYards: Double
    }

    /// - Parameters:
    ///   - directionDeg: start direction, positive right.
    ///   - spinAxisDeg: spin axis tilt, positive curves the ball right.
    ///   - elevationFeet: altitude of the range; thinner air means less drag and lift.
    static func simulate(
        ballMph: Double,
        launchDeg: Double,
        directionDeg: Double,
        spinRpm: Double,
        spinAxisDeg: Double,
        elevationFeet: Double = 0
    ) -> Result {
        let mass = 0.04593
        let radius = 0.021335
        let airDensity = seaLevelAirDensity * airDensityRatio(elevationFeet: elevationFeet)
        let k = 0.5 * airDensity * .pi * radius * radius / mass

        let speed = ballMph * 0.44704
        let launch = launchDeg * .pi / 180
        let direction = directionDeg * .pi / 180
        let tilt = spinAxisDeg * .pi / 180

        // x downrange, y up, z right.
        var vx = speed * cos(launch) * cos(direction)
        var vy = speed * sin(launch)
        var vz = speed * cos(launch) * sin(direction)
        var x = 0.0, y = 0.0, z = 0.0, apex = 0.0
        var omega = max(spinRpm, 0) * 2 * .pi / 60
        let axisY = -sin(tilt), axisZ = cos(tilt)

        let dt = 0.002
        for _ in 0..<15_000 {
            let v = (vx * vx + vy * vy + vz * vz).squareRoot()
            guard v > 0.1 else { break }
            let spinFactor = radius * omega / v
            let cd = max(0.1, 0.2143 + 0.1571 * spinFactor + 0.1663 * (60 - v) / 60)
            let cl = 0.3471 * (1 - exp(-2.1526 * spinFactor / 0.3471))

            // Lift acts along spinAxis × velocity.
            var lx = axisY * vz - axisZ * vy
            var ly = axisZ * vx
            var lz = -axisY * vx
            let liftLength = (lx * lx + ly * ly + lz * lz).squareRoot()
            if liftLength > 0 {
                lx /= liftLength; ly /= liftLength; lz /= liftLength
            }

            vx += (-k * v * cd * vx + k * v * v * cl * lx) * dt
            vy += (-9.81 - k * v * cd * vy + k * v * v * cl * ly) * dt
            vz += (-k * v * cd * vz + k * v * v * cl * lz) * dt
            x += vx * dt
            y += vy * dt
            z += vz * dt
            apex = max(apex, y)
            omega *= exp(-dt / 25)
            if y < 0 { break }
        }

        let yardsPerMeter = 1.09361
        return Result(carryYards: x * yardsPerMeter, apexYards: apex * yardsPerMeter, offlineYards: z * yardsPerMeter)
    }

    /// Density the drag and lift coefficients were fitted at.
    private static let seaLevelAirDensity = 1.194

    /// Standard-atmosphere air density relative to sea level.
    static func airDensityRatio(elevationFeet: Double) -> Double {
        let meters = min(max(elevationFeet, -1500), 15000) * 0.3048
        return pow(1 - 2.25577e-5 * meters, 4.2559)
    }

    /// Estimated backspin when the monitor doesn't measure it. Smash factor stands in for the
    /// club (about 1.48 driver down to 1.23 wedge), fitted to TrackMan tour averages.
    /// Launch angle is left out: it pushed high-smash, high-launch drives to near-zero spin.
    /// Without club speed, falls back to ball speed and launch alone.
    /// Carry changes only a few percent across realistic spins, so this costs little accuracy.
    static func estimatedSpinRpm(ballMph: Double, clubMph: Double?, launchDeg: Double) -> Double {
        let spin: Double
        if let clubMph, clubMph > 0 {
            let smash = min(max(ballMph / clubMph, 1.10), 1.52)
            spin = 40186 - 24806 * smash
        } else {
            spin = 9465 - 47.45 * ballMph + 152.9 * launchDeg
        }
        return min(max(spin, 1500), 11000)
    }
}
