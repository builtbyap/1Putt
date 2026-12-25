import CoreGraphics
import XCTest
@testable import __Putt

final class CourseGeometryTests: XCTestCase {
    func testProjectionPlacesTeeAtOriginAndNorthGreenOnPlusY() {
        let tee = CourseGeometry.LatLon(lat: 40.0, lon: -74.0)
        let green = CourseGeometry.LatLon(lat: 40.001, lon: -74.0)
        let projectedTee = CourseGeometry.toHoleYards(tee, tee: tee, greenEnd: green)
        let projectedGreen = CourseGeometry.toHoleYards(green, tee: tee, greenEnd: green)

        XCTAssertEqual(projectedTee.x, 0, accuracy: 0.01)
        XCTAssertEqual(projectedTee.y, 0, accuracy: 0.01)
        XCTAssertEqual(projectedGreen.x, 0, accuracy: 0.5)
        XCTAssertGreaterThan(projectedGreen.y, 100)
    }

    func testProjectionRotatesEastboundHoleOntoPlusY() {
        let tee = CourseGeometry.LatLon(lat: 40.0, lon: -74.0)
        let green = CourseGeometry.LatLon(lat: 40.0, lon: -73.999)
        let projectedGreen = CourseGeometry.toHoleYards(green, tee: tee, greenEnd: green)
        let eastPoint = CourseGeometry.LatLon(lat: 40.0, lon: -73.9995)
        let projectedEast = CourseGeometry.toHoleYards(eastPoint, tee: tee, greenEnd: green)

        XCTAssertEqual(projectedGreen.x, 0, accuracy: 0.75)
        XCTAssertGreaterThan(projectedGreen.y, 50)
        XCTAssertEqual(projectedEast.x, 0, accuracy: 0.75)
        XCTAssertGreaterThan(projectedEast.y, 20)
    }

    func testEquirectangularYardsMatchKnownNorthOffset() {
        let origin = CourseGeometry.LatLon(lat: 0, lon: 0)
        let north = CourseGeometry.LatLon(lat: 0.001, lon: 0)
        let projected = CourseGeometry.project(north, origin: origin)
        let expectedYards = (0.001 * 110_540.0) / 0.9144
        XCTAssertEqual(projected.x, 0, accuracy: 0.01)
        XCTAssertEqual(projected.y, expectedYards, accuracy: 0.05)
    }

    func testHoleAssignmentIncludesPolygonWithinSixtyYards() {
        let tee = CourseGeometry.LatLon(lat: 40.0, lon: -74.0)
        let green = CourseGeometry.LatLon(lat: 40.002, lon: -74.0)
        let holeLine = [tee, green]

        let near = offset(from: tee, eastYards: 30, northYards: 80)
        let nearPolygon = [
            near,
            offset(from: tee, eastYards: 40, northYards: 80),
            offset(from: tee, eastYards: 40, northYards: 90),
            offset(from: tee, eastYards: 30, northYards: 90)
        ]
        let far = offset(from: tee, eastYards: 90, northYards: 80)
        let farPolygon = [
            far,
            offset(from: tee, eastYards: 100, northYards: 80),
            offset(from: tee, eastYards: 100, northYards: 90),
            offset(from: tee, eastYards: 90, northYards: 90)
        ]

        XCTAssertTrue(CourseGeometry.polygonBelongsToHole(nearPolygon, holeLine: holeLine, tee: tee))
        XCTAssertFalse(CourseGeometry.polygonBelongsToHole(farPolygon, holeLine: holeLine, tee: tee))
    }

    func testGreenContainingHoleEndIsPreferredOverNearerEdge() {
        let end = CourseGeometry.LatLon(lat: 40.0, lon: -74.0)
        let containing = [
            offset(from: end, eastYards: -10, northYards: -10),
            offset(from: end, eastYards: 10, northYards: -10),
            offset(from: end, eastYards: 10, northYards: 10),
            offset(from: end, eastYards: -10, northYards: 10)
        ]
        let nearby = [
            offset(from: end, eastYards: 20, northYards: -5),
            offset(from: end, eastYards: 30, northYards: -5),
            offset(from: end, eastYards: 30, northYards: 5),
            offset(from: end, eastYards: 20, northYards: 5)
        ]

        let chosen = CourseGeometry.green(forHoleEnd: end, greens: [nearby, containing])
        XCTAssertEqual(chosen, containing)
    }

    func testPlayableRequiresNineOrEighteenConsecutiveHolesWithGreens() {
        XCTAssertTrue(CourseGeometry.isPlayable(holeNumbers: Array(1...9), holesHaveGreens: Array(repeating: true, count: 9)))
        XCTAssertTrue(CourseGeometry.isPlayable(holeNumbers: Array(1...18), holesHaveGreens: Array(repeating: true, count: 18)))
        XCTAssertFalse(CourseGeometry.isPlayable(holeNumbers: Array(1...8), holesHaveGreens: Array(repeating: true, count: 8)))
        var missingGreen = Array(repeating: true, count: 9)
        missingGreen[3] = false
        XCTAssertFalse(CourseGeometry.isPlayable(holeNumbers: Array(1...9), holesHaveGreens: missingGreen))
        XCTAssertFalse(CourseGeometry.isPlayable(holeNumbers: [1, 2, 3, 4, 5, 6, 7, 8, 10], holesHaveGreens: Array(repeating: true, count: 9)))
    }

    private func offset(from origin: CourseGeometry.LatLon, eastYards: Double, northYards: Double) -> CourseGeometry.LatLon {
        CourseGeometry.unproject(CGPoint(x: eastYards, y: northYards), origin: origin)
    }
}
