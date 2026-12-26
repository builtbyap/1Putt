import CoreGraphics
import XCTest
import simd
@testable import __Putt

/// Lie detection, penalties, putting, trees and the round flow.
@MainActor
final class Round3DTests: XCTestCase {
    /// Straight 300 yd hole: fairway, pond across it at 150-170 yd, bunker, and a green around the pin.
    private func hole(number: Int = 1, par: Int = 4, extra: [Feature] = []) -> Hole {
        Hole(number: number, par: par, tee: .zero, pin: CGPoint(x: 0, y: 300), features: [
            box(.fairway, -20, 30, 20, 270),
            box(.water, -30, 150, 30, 170),
            box(.bunker, 5, 200, 15, 210),
            box(.green, -15, 285, 15, 315),
            box(.tee, -4, -4, 4, 4)
        ] + extra)
    }

    private func box(_ kind: Feature.Kind, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Feature {
        Feature(kind: kind, polygon: [
            CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)
        ])
    }

    private func at(_ x: Double, _ y: Double) -> HoleLayout.Point { HoleLayout.world(CGPoint(x: x, y: y)) }

    private func flight(to rest: HoleLayout.Point, from start: HoleLayout.Point, layout: HoleLayout) -> FlightResult {
        let points = (0...100).map { index -> TrajectoryPoint in
            let point = start + (rest - start) * (Double(index) / 100)
            return TrajectoryPoint(time: Double(index) / 50, position: SIMD3(point.x, 0, point.y))
        }
        let end = points[100].position
        return FlightResult(
            points: points, landingTime: 2, landing: end, rest: end, carryMeters: simd_distance(rest, start),
            totalMeters: simd_distance(rest, start), apexMeters: 1, descentDeg: 40, spinRpm: 3000, lie: layout.lie(at: rest)
        )
    }

    // MARK: Layout

    func testParFourTeeAimFollowsTheFairwayAndThenThePin() throws {
        let dogleg = Hole(number: 1, par: 4, tee: .zero, pin: CGPoint(x: 0, y: 360), features: [
            box(.fairway, 20, 30, 70, 200),
            box(.fairway, 10, 180, 60, 330),
            box(.fairway, -90, 40, -50, 280),
            box(.green, -16, 340, 16, 380),
            box(.tee, -4, -4, 4, 4)
        ])
        let layout = HoleLayout(hole: dogleg)
        let aim = try XCTUnwrap(layout.fairwayAimPoint(carryYards: 200))
        let aimYard = HoleLayout.yards(aim)
        XCTAssertGreaterThan(aimYard.x, 15, "The drive aims down the dogleg fairway")
        XCTAssertLessThan(aimYard.x, 65)
        XCTAssertEqual(aimYard.y, 200, accuracy: 20)

        let model = round([dogleg])
        XCTAssertNotNil(model.fairwayTarget)
        XCTAssertGreaterThan(model.aimHeading, 0.05, "Tee aim turns toward the fairway, off the pin line")
        model.beginPlay()
        model.rotateAim(by: 0.01)
        XCTAssertNil(model.fairwayTarget, "Turning the aim leaves the fairway target")

        let straight = round([hole()])
        XCTAssertEqual(straight.aimHeading, 0, accuracy: 0.05)
        straight.beginPlay()
        straight.receive(shot(80, 28))
        straight.flightDidFinish()
        XCTAssertNil(straight.fairwayTarget)
        XCTAssertEqual(
            straight.aimHeading,
            HoleLayout.heading(from: straight.ball, to: straight.layout.pin),
            accuracy: 1e-6,
            "After the tee shot the aim is the pin"
        )

        let parThree = round([hole(par: 3)])
        XCTAssertNil(parThree.fairwayTarget)
        XCTAssertEqual(parThree.aimHeading, HoleLayout.heading(from: parThree.ball, to: parThree.layout.pin), accuracy: 1e-6)
    }

    func testAugustaTeeAimStaysOnThisHole() throws {
        let course = try XCTUnwrap(TourCourses.course(osmId: "way/871993734"))
        for hole in course.holes {
            let model = round([hole])
            let label = "Augusta hole \(hole.number), par \(hole.par)"
            if hole.par == 3 {
                XCTAssertNil(model.fairwayTarget, label)
                XCTAssertEqual(model.aimHeading, HoleLayout.heading(from: model.ball, to: model.layout.pin), accuracy: 1e-6, label)
                continue
            }
            let target = try XCTUnwrap(model.fairwayTarget, label)
            XCTAssertEqual(model.layout.lie(at: target), .fairway, "\(label) aims onto the fairway")
            let yard = HoleLayout.yards(target)
            XCTAssertGreaterThan(yard.y, 40, label)
            XCTAssertLessThan(yard.y, hypot(hole.pin.x, hole.pin.y) - 10, label)
            if hole.number == 13 {
                XCTAssertGreaterThan(abs(yard.x), 40, "Hole 13 is a dogleg, so the drive aims off the pin line")
                XCTAssertGreaterThan(abs(model.aimHeading), 0.1, label)
            }
            if hole.number == 1 {
                XCTAssertLessThan(abs(yard.x), 35, "Hole 1 aims down its own fairway")
            }
        }
    }

    func testFrameIsMetersWithGreenTowardNegativeZ() {
        let layout = HoleLayout(hole: hole())
        XCTAssertEqual(layout.pin.x, 0, accuracy: 1e-9)
        XCTAssertEqual(layout.pin.y, -300 * 0.9144, accuracy: 1e-9)
        XCTAssertGreaterThan(at(10, 0).x, 0)
        XCTAssertEqual(HoleLayout.yards(at(12, 34)).y, 34, accuracy: 1e-9)
        XCTAssertEqual(HoleLayout.heading(from: .zero, to: SIMD2(5, 0)), .pi / 2, accuracy: 1e-9)
    }

    func testLie() {
        let layout = HoleLayout(hole: hole())
        XCTAssertEqual(layout.lie(at: at(0, 0)), .tee)
        XCTAssertEqual(layout.lie(at: at(0, 100)), .fairway)
        XCTAssertEqual(layout.lie(at: at(0, 160)), .water)
        XCTAssertEqual(layout.lie(at: at(10, 205)), .bunker, "Bunker wins over the fairway around it")
        XCTAssertEqual(layout.lie(at: at(0, 300)), .green)
        XCTAssertEqual(layout.lie(at: at(30, 100)), .rough)
        XCTAssertEqual(layout.lie(at: at(21, 100)), .firstCut)
        XCTAssertEqual(Lie.firstCut.ballSpeedFactor, 0.96, accuracy: 1e-9)
        XCTAssertEqual(Lie.firstCut.rollFactor, 0.7, accuracy: 1e-9)
        XCTAssertEqual(Lie.rough.rollFactor, 0.4, accuracy: 1e-9)
        XCTAssertEqual(Lie.fairway.rollFactor, 1.0, accuracy: 1e-9)
    }

    func testOutOfBounds() {
        let layout = HoleLayout(hole: hole())
        XCTAssertFalse(layout.isOutOfBounds(at(60, 100)))
        XCTAssertTrue(layout.isOutOfBounds(at(90, 100)))
        // Mapped rough is in play however far out it is.
        let wide = HoleLayout(hole: hole(extra: [box(.rough, 80, 80, 120, 120)]))
        XCTAssertFalse(wide.isOutOfBounds(at(90, 100)))
    }

    // MARK: Rules

    func testPuttingCircles() {
        XCTAssertEqual(PuttingRules.putts(distanceMeters: 1), 1)
        XCTAssertEqual(PuttingRules.putts(distanceMeters: 5), 2)
        XCTAssertEqual(PuttingRules.putts(distanceMeters: 12), 3)
    }

    func testWaterDropIsDryAndNoCloserToThePin() {
        let layout = HoleLayout(hole: hole())
        let start = at(0, 100)
        let outcome = RoundRules.resolve(
            flight(to: at(0, 160), from: start, layout: layout), from: start, previousLie: .fairway, layout: layout
        )
        XCTAssertEqual(outcome.kind, .water)
        XCTAssertEqual(outcome.penaltyStrokes, 1)
        XCTAssertNotEqual(layout.lie(at: outcome.ball), .water)
        XCTAssertGreaterThanOrEqual(simd_distance(outcome.ball, layout.pin), simd_distance(at(0, 150), layout.pin) - 0.01)
        XCTAssertLessThan(simd_distance(outcome.ball, at(0, 150)), 3)
    }

    func testCarryingTheWaterIsNoPenalty() {
        let layout = HoleLayout(hole: hole())
        let outcome = RoundRules.resolve(
            flight(to: at(0, 190), from: at(0, 100), layout: layout), from: at(0, 100), previousLie: .fairway, layout: layout
        )
        XCTAssertEqual(outcome.kind, .inPlay)
        XCTAssertEqual(outcome.penaltyStrokes, 0)
    }

    func testOutOfBoundsReplaysFromThePreviousSpot() {
        let layout = HoleLayout(hole: hole())
        let outcome = RoundRules.resolve(
            flight(to: at(150, 100), from: .zero, layout: layout), from: .zero, previousLie: .tee, layout: layout
        )
        XCTAssertEqual(outcome, ShotOutcome(kind: .outOfBounds, ball: .zero, lie: .tee, penaltyStrokes: 1))
    }

    func testGreenAddsPutts() {
        let layout = HoleLayout(hole: hole())
        let outcome = RoundRules.resolve(
            flight(to: at(0, 296), from: at(0, 200), layout: layout), from: at(0, 200), previousLie: .fairway, layout: layout
        )
        XCTAssertEqual(outcome.kind, .onGreen(putts: 2))
    }

    func testScoring() {
        let first = HoleScore(number: 1, par: 4, shots: 2, penalties: 1, putts: 2)
        XCTAssertEqual(first.strokes, 5)
        XCTAssertEqual(first.versusPar, 1)
        let unknownPar = HoleScore(number: 2, par: 0, shots: 3, putts: 1)
        XCTAssertNil(unknownPar.versusPar)
        XCTAssertEqual(RoundRules.versusPar([first, unknownPar, HoleScore(number: 3, par: 3, shots: 1, putts: 1)]), 0)
        XCTAssertEqual(HoleScore.label(versusPar: 0), "E")
        XCTAssertEqual(HoleScore.label(versusPar: 2), "+2")
    }

    // MARK: Trees

    func testTreesAreStableCappedAndOffTheFairway() {
        let layout = HoleLayout(hole: hole(extra: [
            Feature(kind: .tree, polygon: [CGPoint(x: 25, y: 50)]),
            box(.woods, -400, -400, 400, 700)
        ]))
        let bounds = layout.holeBounds.insetBy(dx: -300, dy: -300)
        let trees = TreeScatter.trees(layout: layout, bounds: bounds, seed: "way/1#1")
        XCTAssertEqual(trees, TreeScatter.trees(layout: layout, bounds: bounds, seed: "way/1#1"))
        XCTAssertNotEqual(trees, TreeScatter.trees(layout: layout, bounds: bounds, seed: "way/1#2"))
        XCTAssertEqual(trees.count, TreeScatter.maxTrees)
        XCTAssertEqual(trees.first?.position, at(25, 50))
        XCTAssertTrue(trees.allSatisfy { layout.lie(at: $0.position) == .rough })
    }

    func testTreeDensity() {
        let layout = HoleLayout(hole: hole(extra: [box(.woods, 40, 0, 140, 100)]))
        let trees = TreeScatter.trees(layout: layout, bounds: layout.holeBounds.insetBy(dx: -200, dy: -200), seed: "a")
        let expected = 100 * 100 * 0.9144 * 0.9144 / 60
        XCTAssertEqual(Double(trees.count), expected, accuracy: expected * 0.15)
    }

    // MARK: Saved courses

    func testCoursesSavedBeforeTreesStillDecode() throws {
        let old = #"{"osmId":"way/1","name":"Old","holes":[{"number":1,"par":4,"tee":[0,0],"pin":[0,300],"features":[{"kind":"green","polygon":[[0,0],[1,0],[1,1]]}]}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Course.self, from: Data(old.utf8)).holes[0].features[0].kind, .green)
        let course = Course(osmId: "way/2", name: "New", holes: [hole(extra: [box(.woods, 0, 0, 1, 1)])])
        XCTAssertEqual(try JSONDecoder().decode(Course.self, from: JSONEncoder().encode(course)), course)
    }

    func testImporterReadsTreesAndWoods() throws {
        let json = """
        {"elements":[
        {"type":"way","id":1,"tags":{"golf":"hole","ref":"1","par":"3"},"geometry":[{"lat":40,"lon":-74},{"lat":40.001,"lon":-74}]},
        {"type":"way","id":2,"tags":{"golf":"green"},"geometry":[{"lat":40.0009,"lon":-74.0001},{"lat":40.0009,"lon":-73.9999},{"lat":40.0011,"lon":-73.9999},{"lat":40.0011,"lon":-74.0001}]},
        {"type":"node","id":3,"lat":40.0005,"lon":-74.0003,"tags":{"natural":"tree"}},
        {"type":"node","id":4,"lat":40.02,"lon":-74,"tags":{"natural":"tree"}},
        {"type":"way","id":5,"tags":{"landuse":"forest"},"geometry":[{"lat":39.9,"lon":-74.1},{"lat":39.9,"lon":-73.9},{"lat":40.1,"lon":-73.9},{"lat":40.1,"lon":-74.1}]}
        ]}
        """
        let elements = try JSONDecoder().decode(OverpassResponse.self, from: Data(json.utf8)).elements
        let features = try CourseImporter.buildCourse(osmId: "way/9", name: "T", elements: elements).holes[0].features
        XCTAssertEqual(features.filter { $0.kind == .tree }.count, 1, "The far tree belongs to another hole")
        XCTAssertEqual(features.filter { $0.kind == .woods }.count, 1, "The hole is cut through this wood")
    }

    // MARK: Round flow

    private func shot(_ mph: Double?, _ launch: Double?, direction: Double = 0, spin: Double? = nil) -> LaunchMonitorLink.Shot {
        var json: [String: Any] = ["direction_deg": direction, "club_mph": 80]
        json["ball_mph"] = mph
        json["launch_deg"] = launch
        json["spin_rpm"] = spin
        return LaunchMonitorLink.Shot(json: json, fallbackShot: 1)!
    }

    private func round(_ holes: [Hole]) -> Round3DViewModel {
        Round3DViewModel(course: Course(osmId: "way/1", name: "Test", holes: holes), holes: holes, pace: 0)
    }

    func testShotsAreIgnoredWhileTheBallIsMoving() {
        let model = round([hole()])
        model.beginPlay()
        model.receive(shot(80, 28))
        XCTAssertEqual(model.phase, .flying)
        model.receive(shot(80, 28))
        XCTAssertEqual(model.score.strokes, 1)
        model.flightDidFinish()
        XCTAssertEqual(model.phase, .address)
        XCTAssertEqual(model.lie, .fairway)
    }

    func testChippingStartsAtSixtyYards() {
        XCTAssertTrue(RoundRules.isChip(yards: 12))
        XCTAssertTrue(RoundRules.isChip(yards: 60))
        XCTAssertTrue(RoundRules.isChip(yards: 60.4), "Reads 60 on screen")
        XCTAssertFalse(RoundRules.isChip(yards: 60.6))
        XCTAssertFalse(RoundRules.isChip(yards: 300))
    }

    func testDistanceToPlayIsOnlySetBetweenShots() {
        let model = round([hole()])
        XCTAssertEqual(model.yardsToPlay ?? 0, 300, accuracy: 0.01)
        model.beginPlay()
        model.receive(shot(80, 28))
        XCTAssertNil(model.yardsToPlay, "The mode must not change while the ball moves")
        model.flightDidFinish()
        XCTAssertEqual(model.yardsToPlay ?? 0, model.yardsToPin, accuracy: 0.01)
    }

    func testShotWithoutSpeedOrLaunchIsNotAStroke() {
        let model = round([hole()])
        model.beginPlay()
        model.receive(shot(nil, 20))
        model.receive(shot(80, nil))
        XCTAssertEqual(model.score.strokes, 0)
        XCTAssertEqual(model.phase, .address)
        XCTAssertNotNil(model.message)
    }

    func testRoughSlowsTheNextShot() {
        let model = round([hole()])
        model.beginPlay()
        model.receive(shot(80, 28, direction: 25))
        model.flightDidFinish()
        XCTAssertEqual(model.lie, .rough)
        model.receive(shot(60, 30))
        let expected = BallFlightSimulator.simulate(
            ShotInput(ballMph: 60 * 0.92, launchDeg: 30), from: .zero, aimHeading: 0
        ) { _ in .rough }
        XCTAssertEqual(model.flight?.carryMeters ?? 0, expected.carryMeters, accuracy: 0.01)
    }

    func testRoundRunsFromTeeToScorecard() {
        // A 36 yd hole that one chip reaches.
        func short(_ number: Int) -> Hole {
            Hole(number: number, par: 3, tee: .zero, pin: CGPoint(x: 0, y: 36), features: [box(.green, -15, 20, 15, 60)])
        }
        let model = round([short(1), short(2)])
        for number in 1...2 {
            XCTAssertEqual(model.hole.number, number)
            model.beginPlay()
            model.receive(shot(41, 39))
            model.flightDidFinish()
            XCTAssertEqual(model.phase, .holeSummary)
            XCTAssertEqual(model.score.shots, 1)
            XCTAssertGreaterThanOrEqual(model.score.putts, 1)
            model.nextHole()
        }
        XCTAssertEqual(model.phase, .scorecard)
        XCTAssertEqual(model.roundVersusPar, model.scores.compactMap(\.versusPar).reduce(0, +))
    }
}
