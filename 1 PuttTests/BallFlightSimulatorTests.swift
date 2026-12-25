import XCTest
import simd
@testable import __Putt

final class BallFlightSimulatorTests: XCTestCase {
    func testReferenceCarries() {
        for (mph, launch, yards) in [(41.0, 39.0, 36.0), (24, 35, 13), (32, 37, 22)] {
            let carry = fly(ShotInput(ballMph: mph, launchDeg: launch)).carryYards
            print("REFERENCE \(mph) mph \(launch) deg: \(carry) yd, expected \(yards)")
            XCTAssertEqual(carry, yards, accuracy: yards * 0.15)
        }
    }

    func testDirectionAndAimTurnRight() {
        let pushed = fly(ShotInput(ballMph: 80, launchDeg: 25, directionDeg: 10))
        XCTAssertGreaterThan(pushed.landing.x, 5)
        XCTAssertLessThan(pushed.landing.z, 0)
        let aimed = fly(ShotInput(ballMph: 80, launchDeg: 25), heading: 10 * .pi / 180)
        XCTAssertEqual(aimed.landing.x, pushed.landing.x, accuracy: 1e-6)
    }

    func testPositiveSpinAxisCurvesRight() {
        XCTAssertGreaterThan(fly(ShotInput(ballMph: 140, launchDeg: 14, spinRpm: 3500, spinAxisDeg: 15)).landing.x, 3)
        XCTAssertLessThan(fly(ShotInput(ballMph: 140, launchDeg: 14, spinRpm: 3500, spinAxisDeg: -15)).landing.x, -3)
        XCTAssertEqual(fly(ShotInput(ballMph: 140, launchDeg: 14, spinRpm: 3500)).landing.x, 0, accuracy: 1e-6)
    }

    func testSurfaceControlsRoll() {
        let shot = ShotInput(ballMph: 80, launchDeg: 25)
        func roll(_ lie: Lie) -> Double {
            let flight = fly(shot, lie: lie)
            return flight.totalMeters - flight.carryMeters
        }
        let fairway = roll(.fairway)
        XCTAssertGreaterThan(fairway, 1)
        XCTAssertEqual(roll(.rough), fairway * 0.4, accuracy: 0.01)
        XCTAssertEqual(roll(.green), fairway * 0.8, accuracy: 0.01)
        XCTAssertEqual(roll(.bunker), fairway * 0.05, accuracy: 0.01)
        XCTAssertEqual(roll(.water), 0, accuracy: 1e-9)
    }

    func testSteeperLandingRollsLess() {
        XCTAssertGreaterThan(
            BallFlightSimulator.rollMeters(carryMeters: 100, descentDeg: 30),
            BallFlightSimulator.rollMeters(carryMeters: 100, descentDeg: 50)
        )
    }

    func testRollStopsWhenItReachesWater() {
        let shot = ShotInput(ballMph: 150, launchDeg: 12, spinRpm: 2600)
        let edge = fly(shot).landing.z - 2
        let flight = BallFlightSimulator.simulate(shot, from: .zero, aimHeading: 0) { $0.y < edge ? .water : .fairway }
        XCTAssertEqual(flight.lie, .water)
        XCTAssertEqual(flight.rest.z, edge, accuracy: 0.11)
    }

    func testToppedBallStillMoves() {
        let flight = fly(ShotInput(ballMph: 40, launchDeg: -2))
        XCTAssertGreaterThan(flight.totalMeters, 5)
        XCTAssertLessThanOrEqual(flight.totalMeters, 40.1)
    }

    func testTimesIncreaseAndPlaybackEndsAtRest() {
        let flight = fly(ShotInput(ballMph: 100, launchDeg: 22, spinRpm: 7000))
        XCTAssertTrue(zip(flight.points, flight.points.dropFirst()).allSatisfy { $0.time <= $1.time })
        XCTAssertEqual(flight.position(at: flight.duration + 1), flight.rest)
        XCTAssertGreaterThan(flight.apexMeters, 5)
    }

    func testTerrainHeightMovesTheLanding() {
        struct Plateau: TerrainProvider {
            func height(atX x: Float, z: Float) -> Float { z < -20 ? 5 : 0 }
        }
        let shot = ShotInput(ballMph: 80, launchDeg: 30)
        let raised = BallFlightSimulator.simulate(shot, from: .zero, aimHeading: 0, terrain: Plateau()) { _ in .fairway }
        XCTAssertEqual(raised.rest.y, 5, accuracy: 1e-6)
        XCTAssertLessThan(raised.carryMeters, fly(shot).carryMeters)
    }

    func testEstimatedSpinIsClamped() {
        XCTAssertEqual(BallFlightSimulator.estimatedSpinRpm(ballMph: 41, launchDeg: 39), 4020, accuracy: 1e-9)
        XCTAssertEqual(BallFlightSimulator.estimatedSpinRpm(ballMph: 5, launchDeg: 5), 1500)
        XCTAssertEqual(BallFlightSimulator.estimatedSpinRpm(ballMph: 170, launchDeg: 12), 9000)
    }

    private func fly(_ shot: ShotInput, heading: Double = 0, lie: Lie = .fairway) -> FlightResult {
        BallFlightSimulator.simulate(shot, from: .zero, aimHeading: heading) { _ in lie }
    }
}
