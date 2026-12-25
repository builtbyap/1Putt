import CoreGraphics
import XCTest
@testable import __Putt

/// The PGA Tour courses that ship inside the app.
@MainActor
final class TourCoursesTests: XCTestCase {
    func testTheListIsBundled() {
        XCTAssertGreaterThan(TourCourses.all.count, 70)
        XCTAssertEqual(Set(TourCourses.all.map(\.osmId)).count, TourCourses.all.count, "One entry per course")
        XCTAssertEqual(Set(TourCourses.all.map(\.name)).count, TourCourses.all.count)
        for listing in TourCourses.all {
            XCTAssertNotNil(listing.summary, listing.name)
            XCTAssertFalse(listing.event.isEmpty, listing.name)
            XCTAssertTrue((-90...90).contains(listing.latitude) && (-180...180).contains(listing.longitude), listing.name)
        }
    }

    func testEveryCourseIsPlayable() throws {
        for listing in TourCourses.all {
            let course = try XCTUnwrap(TourCourses.course(osmId: listing.osmId), listing.name)
            XCTAssertEqual(course.osmId, listing.osmId)
            XCTAssertEqual(course.name, listing.name)
            XCTAssertEqual(course.holes.map(\.number), Array(1...18), listing.name)
            XCTAssertTrue(CourseImporter.isMapped(course), listing.name)
            // The canopy map has no data for Bermuda.
            XCTAssertEqual(course.hasCanopyTrees, listing.file != "tour-portroyal", listing.name)
            XCTAssertTrue((69...73).contains(course.holes.map(\.par).reduce(0, +)), listing.name)

            var total = 0.0
            for hole in course.holes {
                let yards = hypot(hole.pin.x - hole.tee.x, hole.pin.y - hole.tee.y)
                total += yards
                let label = "\(listing.name), hole \(hole.number), par \(hole.par), \(Int(yards)) yards"
                switch hole.par {
                case 3: XCTAssertTrue((90...300).contains(yards), label)
                case 4: XCTAssertTrue((230...560).contains(yards), label)
                // In a straight line, which is short on a hole that bends around a lake.
                case 5: XCTAssertTrue((340...700).contains(yards), label)
                default: XCTFail(label)
                }
                if hole.par > 3 {
                    XCTAssertTrue(hole.features.contains { $0.kind == .fairway }, "\(label) has no fairway")
                }
            }
            XCTAssertTrue((6000...7900).contains(total), "\(listing.name) is \(Int(total)) yards")
        }
    }

    func testABundledCourseOpensWithoutADownload() async throws {
        let listing = try XCTUnwrap(TourCourses.listing(osmId: "relation/1783123"))
        let start = ContinuousClock.now
        let course = try await CourseImporter.importCourse(try XCTUnwrap(listing.summary))
        XCTAssertEqual(course.name, listing.name)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        XCTAssertFalse(CourseImporter.canRefresh(course), "A download would undo the scorecard fixes")
    }

    func testSearchLooksAtNamePlaceAndTournament() {
        let course = TourCourse(
            osmId: "way/1", name: "Augusta National Golf Club", place: "Augusta, Georgia", event: "Masters Tournament",
            latitude: 33.5, longitude: -82, file: "x"
        )
        XCTAssertTrue(course.matches("masters"))
        XCTAssertTrue(course.matches("georgia national"))
        XCTAssertTrue(course.matches(""))
        XCTAssertFalse(course.matches("pebble"))
    }

    func testPlainWaterBecomesAHazard() throws {
        func way(_ id: Int64, _ tags: [String: String], _ points: [(Double, Double)]) -> OverpassElement {
            OverpassElement(type: "way", id: id, tags: tags, geometry: points.map { OverpassPoint(lat: $0.0, lon: $0.1) })
        }
        let course = try CourseImporter.buildCourse(osmId: "way/1", name: "Pond", elements: [
            way(1, ["golf": "hole", "ref": "1", "par": "3"], [(40, -80), (40.0015, -80)]),
            way(2, ["golf": "green"], [(40.0014, -80.0001), (40.0014, -79.9999), (40.0016, -79.9999), (40.0016, -80.0001)]),
            way(3, ["natural": "water"], [(40.0006, -80.0002), (40.0006, -79.9998), (40.001, -79.9998), (40.001, -80.0002)])
        ])
        XCTAssertEqual(course.holes[0].features.filter { $0.kind == .water }.count, 1)
    }

    /// Fairways with bunkers cut out of them are mapped as a relation, sometimes in pieces.
    func testAFairwayInPiecesIsJoined() throws {
        func point(_ lat: Double, _ lon: Double) -> OverpassPoint { OverpassPoint(lat: lat, lon: lon) }
        let a = point(40, -80), b = point(40, -79.999), c = point(40.001, -79.999), d = point(40.001, -80)
        let hole = [point(40.0004, -79.9996), point(40.0004, -79.9994), point(40.0006, -79.9994), point(40.0004, -79.9996)]
        let fairway = OverpassElement(type: "relation", id: 1, tags: ["golf": "fairway"], members: [
            OverpassMember(type: "way", role: "outer", geometry: [a, b, c]),
            OverpassMember(type: "way", role: "outer", geometry: [a, d, c]),
            OverpassMember(type: "way", role: "inner", geometry: hole)
        ])
        let outline = try XCTUnwrap(fairway.outlines.first)
        XCTAssertEqual(fairway.outlines.count, 1, "The cut-out isn't a fairway")
        XCTAssertEqual(outline.type, "way")
        XCTAssertEqual(outline.tags?["golf"], "fairway")
        XCTAssertEqual(outline.geometry?.count, 5)
        XCTAssertEqual(outline.geometry?.first, outline.geometry?.last)

        let broken = OverpassElement(type: "relation", id: 2, members: [
            OverpassMember(type: "way", role: "outer", geometry: [a, b, c])
        ])
        XCTAssertTrue(broken.outlines.isEmpty, "An outline that doesn't close can't be drawn")
    }

    /// One green missing from the map must not send the hole to its neighbor's green.
    func testAMissingGreenIsDrawnWhereTheHoleEnds() throws {
        func way(_ id: Int64, _ tags: [String: String], _ points: [(Double, Double)]) -> OverpassElement {
            OverpassElement(type: "way", id: id, tags: tags, geometry: points.map { OverpassPoint(lat: $0.0, lon: $0.1) })
        }
        let green = way(3, ["golf": "green"], [(40.0014, -80.0001), (40.0014, -79.9999), (40.0016, -79.9999), (40.0016, -80.0001)])
        let holes = [
            way(1, ["golf": "hole", "ref": "1", "par": "3"], [(40, -80), (40.0015, -80)]),
            way(2, ["golf": "hole", "ref": "2", "par": "4"], [(40.002, -80), (40.005, -80)])
        ]
        let course = try CourseImporter.buildCourse(osmId: "way/1", name: "Gap", elements: holes + [green])
        for hole in course.holes {
            let line = holes[hole.number - 1].geometry!.map { CourseGeometry.LatLon(lat: $0.lat, lon: $0.lon) }
            let yards = CourseGeometry.yardsBetween(line[0], line[1])
            XCTAssertEqual(hypot(hole.pin.x - hole.tee.x, hole.pin.y - hole.tee.y), yards, accuracy: 3)
            XCTAssertEqual(hole.features.filter { $0.kind == .green }.count, 1)
        }
        let bare = try CourseImporter.buildCourse(osmId: "way/1", name: "Bare", elements: holes)
        XCTAssertFalse(CourseImporter.isMapped(bare), "Without any greens a course isn't mapped")
    }

    func testAHoleMappedFromGreenToTeeIsTurnedAround() {
        let tee = CourseGeometry.LatLon(lat: 40, lon: -80), end = CourseGeometry.LatLon(lat: 40.003, lon: -80)
        let green = [(40.0029, -80.0001), (40.0029, -79.9999), (40.0031, -79.9999), (40.0031, -80.0001)]
            .map { CourseGeometry.LatLon(lat: $0.0, lon: $0.1) }
        XCTAssertEqual(CourseGeometry.teeFirst([end, tee], greens: [green]), [tee, end])
        XCTAssertEqual(CourseGeometry.teeFirst([tee, end], greens: [green]), [tee, end])
        XCTAssertEqual(CourseGeometry.teeFirst([end, tee], greens: []), [end, tee], "Nothing to go by")
    }
}
