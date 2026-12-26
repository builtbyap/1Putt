import CoreGraphics
import XCTest
@testable import __Putt

/// Mapped holes fed to the course template, and the ground each course is given.
final class XotraxCourseTests: XCTestCase {
    func testTourCoursesGetTheTemplateGroundThatMatchesTheirPlace() throws {
        let expected: [(String, CourseStyle)] = [
            ("Adare Manor", .parkland),
            ("Augusta National Golf Club", .parkland),
            ("St Andrews, Old Course", .links),
            ("Pebble Beach Golf Links", .links),
            ("Royal Portrush, Dunluce Links", .links),
            ("TPC Scottsdale, Stadium Course", .desert),
            ("Black Desert Resort", .desert),
            ("TPC Summerlin", .desert),
            ("Kapalua, Plantation Course", .tropical),
            ("Albany Golf Course", .tropical),
            ("Port Royal Golf Course", .tropical),
        ]
        for (name, style) in expected {
            let listing = try XCTUnwrap(TourCourses.all.first { $0.name == name }, name)
            let course = try XCTUnwrap(TourCourses.course(osmId: listing.osmId), name)
            XCTAssertEqual(CourseEnvironment.style(for: course), style, name)
        }
    }

    func testAMappedHoleKeepsItsLineAndPlayingSurfaces() throws {
        let listing = try XCTUnwrap(TourCourses.all.first { $0.name == "Adare Manor" })
        let course = try XCTUnwrap(TourCourses.course(osmId: listing.osmId))
        let hole = course.holes[0]
        let json = try CourseMapExport.mapJSON(course: course, hole: hole)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let features = try XCTUnwrap(root["features"] as? [[String: Any]])

        let line = try XCTUnwrap(features.first { feature in
            (feature["properties"] as? [String: Any])?["golf"] as? String == "hole"
        })
        let geometry = try XCTUnwrap(line["geometry"] as? [String: Any])
        let coordinates = try XCTUnwrap(geometry["coordinates"] as? [[Double]])
        XCTAssertEqual(coordinates.count, 2)
        XCTAssertEqual(coordinates[0][1], listing.latitude, accuracy: 0.0002)
        XCTAssertEqual(coordinates[0][0], listing.longitude, accuracy: 0.0002)

        func count(_ key: String, _ value: String) -> Int {
            features.filter { ($0["properties"] as? [String: Any])?[key] as? String == value }.count
        }
        XCTAssertEqual(count("golf", "green"), hole.features.filter { $0.kind == .green }.count)
        XCTAssertEqual(count("golf", "fairway"), hole.features.filter { $0.kind == .fairway }.count)
        XCTAssertEqual(count("golf", "bunker"), hole.features.filter { $0.kind == .bunker }.count)
        XCTAssertGreaterThan(count("golf", "green"), 0)

        // The pin sits ahead of the tee, about as far as the mapped hole.
        let yards = hypot(hole.pin.x - hole.tee.x, hole.pin.y - hole.tee.y)
        let north = (coordinates[1][1] - coordinates[0][1]) * CourseMapExport.metersPerDegreeLat
        let east = (coordinates[1][0] - coordinates[0][0]) * CourseMapExport.metersPerDegreeLon
            * cos(listing.latitude * .pi / 180)
        XCTAssertEqual(hypot(east, north) / CourseGeometry.metersPerYard, yards, accuracy: 1.5)
    }

    func testTheCourseTemplateIsInTheApp() throws {
        let url = Bundle.main.url(forResource: "course", withExtension: "html")
            ?? Bundle.main.url(forResource: "course", withExtension: "html", subdirectory: "Web")
        let html = try String(contentsOf: try XCTUnwrap(url), encoding: .utf8)
        XCTAssertTrue(html.contains("function bestTarget()"))
        XCTAssertTrue(html.contains("function courseUI()"))
        XCTAssertTrue(html.contains("function showStats("))
        XCTAssertTrue(html.contains("function liveNumbers("))
        XCTAssertTrue(html.contains("id=\"stats\""))
        XCTAssertTrue(html.contains("drop=Math.atan(.12*Math.tan(camera.fov*Math.PI/360))"))
        XCTAssertTrue(html.contains("body.app .bar,body.app.range .bar,body.app.range.open .bar,body.app #pins{display:none!important}"))
    }

    func testTheRangeTemplateHasTheDrivingRangeAndTargetRange() throws {
        let url = try XCTUnwrap(
            Bundle.main.url(forResource: "range", withExtension: "html")
                ?? Bundle.main.url(forResource: "range", withExtension: "html", subdirectory: "Web")
        )
        let html = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(html.contains("openDrivingRange"))
        XCTAssertTrue(html.contains("Cinder Oak Range"))
        XCTAssertTrue(html.contains("Pinehollow Range"))
        XCTAssertTrue(html.contains("setFocus"))
        XCTAssertTrue(html.contains("drop=Math.atan(.12*Math.tan(camera.fov*Math.PI/360))"))
        XCTAssertTrue(html.contains("if(W.H.range?.open){}else if(s.putt)"))
        XCTAssertTrue(html.contains("material.uniforms.done.value=s.along[i]"))
        XCTAssertTrue(html.contains("setClub:n=>{if(!W?.H.range||S.shot)"))
        XCTAssertTrue(html.contains("id=\"stats\""))
        XCTAssertTrue(html.contains("id=\"birds\""))
        XCTAssertTrue(html.contains("W.f.height(x,z)+3.4"))
        XCTAssertTrue(html.contains("viewport-fit=cover"))
        XCTAssertTrue(html.contains("--sl:max(12px,env(safe-area-inset-left))"))
        XCTAssertTrue(html.contains("shot squares: two columns of four from the top left"))
        XCTAssertTrue(html.contains(".range.range #stats{left:var(--sl)!important;top:var(--mt)!important"))
        XCTAssertTrue(html.contains(".range.open #recent{left:var(--sl)!important;top:calc(var(--mt) + var(--mh)*4 + 18px)"))
        XCTAssertTrue(html.contains("body.app .bar,body.app.range .bar,body.app.range.open .bar,body.app #pins{display:none!important}"))
        XCTAssertTrue(html.contains("function showStats("))
        XCTAssertTrue(html.contains("clubSpeed"))
        XCTAssertTrue(html.contains("function setDistances("))
        XCTAssertTrue(html.contains("function liveNumbers("))
        XCTAssertTrue(html.contains("body.app.range #birds{top:8px!important}"))
        XCTAssertTrue(html.contains("innerHeight<=560&&camera.aspect>1.2?.4:.12"))
    }
}
