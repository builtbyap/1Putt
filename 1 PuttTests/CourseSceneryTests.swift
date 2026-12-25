import Compression
import CoreGraphics
import XCTest
import simd
@testable import __Putt

/// Trees from the canopy map, dug-out bunkers, missing fairways and the painted ground.
@MainActor
final class CourseSceneryTests: XCTestCase {
    private func box(_ kind: Feature.Kind, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Feature {
        Feature(kind: kind, polygon: [
            CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)
        ])
    }

    private func layout(_ features: [Feature]) -> HoleLayout {
        HoleLayout(hole: Hole(number: 1, par: 4, tee: .zero, pin: CGPoint(x: 0, y: 300), features: features))
    }

    private func at(_ x: Double, _ y: Double) -> HoleLayout.Point { HoleLayout.world(CGPoint(x: x, y: y)) }

    private func height(_ terrain: BunkerTerrain, _ x: Double, _ y: Double) -> Double {
        let point = at(x, y)
        return Double(terrain.height(atX: Float(point.x), z: Float(point.y)))
    }

    // MARK: Bunkers

    func testBunkersAreDugOutByPositionAndSize() {
        let terrain = BunkerTerrain(layout: layout([
            box(.green, -15, 285, 15, 315),
            box(.bunker, 20, 290, 34, 304), // beside the green
            box(.bunker, 20, 150, 34, 164), // along the fairway
            box(.bunker, -30, 150, -28.5, 151.5) // tiny
        ]))
        XCTAssertEqual(height(terrain, 27, 297), -1.4, accuracy: 0.3)
        XCTAssertEqual(height(terrain, 27, 157), -0.8, accuracy: 0.17)
        XCTAssertGreaterThan(height(terrain, -29.25, 150.75), -0.45, "A tiny bunker can't be deep")
        XCTAssertLessThan(height(terrain, -29.25, 150.75), -0.05)
    }

    func testBunkerIsLevelWithTheGrassAtItsEdge() {
        let terrain = BunkerTerrain(layout: layout([box(.bunker, 20, 150, 34, 164)]))
        XCTAssertEqual(height(terrain, 19.9, 157), 0)
        XCTAssertEqual(height(terrain, 20.05, 157), 0, accuracy: 0.01)
        XCTAssertEqual(height(terrain, 0, 0), 0)
        XCTAssertLessThan(height(terrain, 21, 157), height(terrain, 20.4, 157), "The face falls away from the edge")
        XCTAssertLessThan(height(terrain, 27, 160.5), height(terrain, 27, 153.5), "Deeper on the side facing the green")
    }

    func testShotFromABunkerClearsTheFace() {
        let hole = layout([box(.green, -15, 285, 15, 315), box(.bunker, -8, 265, 8, 281)])
        let terrain = BunkerTerrain(layout: hole)
        // Close to the front face, played low.
        let result = BallFlightSimulator.simulate(
            ShotInput(ballMph: 40, launchDeg: 20), from: at(0, 278), aimHeading: 0, terrain: terrain
        ) { hole.lie(at: $0) }
        XCTAssertGreaterThan(result.carryYards, 10)
        XCTAssertNotEqual(result.lie, .bunker)
        XCTAssertEqual(result.rest.y, 0, accuracy: 0.001)
    }

    func testBallRunsDownTheFaceToTheFloor() {
        let hole = layout([box(.bunker, -10, 100, 10, 120)])
        let terrain = BunkerTerrain(layout: hole)
        // Find a shot that pitches on the near face.
        let landed = stride(from: 60.0, through: 130, by: 0.1).lazy.map { mph in
            BallFlightSimulator.simulate(ShotInput(ballMph: mph, launchDeg: 45), from: .zero, aimHeading: 0, terrain: terrain) {
                hole.lie(at: $0)
            }
        }.first { hole.lie(at: .init($0.landing.x, $0.landing.z)) == .bunker }
        guard let landed else { return XCTFail("No shot reached the bunker") }
        XCTAssertEqual(landed.lie, .bunker)
        XCTAssertLessThan(landed.rest.y, -0.5)
        XCTAssertEqual(landed.points.map(\.time), landed.points.map(\.time).sorted())
    }

    func testBunkerModelFollowsTheMappedOutlineAndDepth() {
        let polygon = box(.bunker, 20, 150, 34, 164).polygon.map { yard -> CGPoint in
            let point = HoleLayout.world(yard)
            return CGPoint(x: point.x, y: point.y)
        }
        let terrain = BunkerTerrain(layout: layout([box(.bunker, 20, 150, 34, 164)]))
        let bunker = terrain.bunkers[0]
        let center = CourseGeometry.centroid(of: polygon)
        let turn = BunkerShape.turn(for: polygon)

        let middle = BunkerShape.place(SIMD3(Float(BunkerShape.sandCenter.x), -0.49, Float(BunkerShape.sandCenter.y)), turn: turn, polygon: polygon, center: center)
        XCTAssertEqual(Double(middle.x), Double(center.x), accuracy: 0.05)
        XCTAssertEqual(Double(middle.y), Double(center.y), accuracy: 0.05)

        let edgeAngle = 0.0
        let edgeRadius = BunkerShape.sandRadius(angle: edgeAngle)
        let local = SIMD3(
            Float(BunkerShape.sandCenter.x + cos(edgeAngle) * edgeRadius),
            0,
            Float(BunkerShape.sandCenter.y + sin(edgeAngle) * edgeRadius)
        )
        let edge = BunkerShape.place(local, turn: turn, polygon: polygon, center: center)
        XCTAssertEqual(CourseGeometry.distance(CGPoint(x: Double(edge.x), y: Double(edge.y)), toPolygon: polygon), 0, accuracy: 0.35)
        XCTAssertTrue(CourseGeometry.pointInPolygon(CGPoint(x: Double(edge.x), y: Double(edge.y)), polygon: polygon)
            || CourseGeometry.distance(CGPoint(x: Double(edge.x), y: Double(edge.y)), toPolygon: polygon) < 0.35)

        let floor = BunkerShape.height(modelY: -Float(BunkerShape.floorDepth), ground: terrain.height(atX: Float(center.x), z: Float(center.y)), depth: bunker.depth)
        XCTAssertEqual(Double(floor), Double(terrain.height(atX: Float(center.x), z: Float(center.y))) + Double(BunkerShape.surfaceLift), accuracy: 0.001)
        XCTAssertLessThan(floor, -0.6, "A fairway bunker keeps the mapping depth")
        let lip = BunkerShape.height(modelY: Float(BunkerShape.lipHeight), ground: 0, depth: bunker.depth)
        XCTAssertGreaterThan(lip, 0.15)
        XCTAssertLessThan(lip, 0.8)
    }

    func testGroundMeshFollowsTheBunkers() {
        let hole = layout([box(.bunker, 20, 150, 34, 164)])
        let bounds = CGRect(x: -64, y: -320, width: 128, height: 352)
        let mesh = Course3DBuilder.groundMesh(bounds, terrain: BunkerTerrain(layout: hole))
        XCTAssertEqual(mesh.positions.map(\.y).max(), 0)
        XCTAssertLessThan(mesh.positions.map(\.y).min() ?? 0, -0.7)
        XCTAssertLessThan(mesh.indices.count / 3, 5000, "Only the bunker needs fine triangles")
        var area: Float = 0
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.positions[Int(mesh.indices[i])], b = mesh.positions[Int(mesh.indices[i + 1])], c = mesh.positions[Int(mesh.indices[i + 2])]
            let up = simd_cross(b - a, c - a).y
            XCTAssertGreaterThan(up, 0, "Every triangle faces up")
            area += up / 2
        }
        XCTAssertEqual(area, 128 * 352, accuracy: 5, "No holes and no overlaps")
    }

    // MARK: Fairways

    func testHoleWithoutAFairwayGetsOneAlongItsBend() throws {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 220), CGPoint(x: 0, y: 420)]
        let strip = try XCTUnwrap(CourseGeometry.missingFairway(along: line, mapped: []))
        XCTAssertTrue(CourseGeometry.pointInPolygon(CGPoint(x: 48, y: 220), polygon: strip))
        XCTAssertFalse(CourseGeometry.pointInPolygon(CGPoint(x: 0, y: 220), polygon: strip), "It follows the dogleg")
        XCTAssertFalse(CourseGeometry.pointInPolygon(CGPoint(x: 15, y: 50), polygon: strip), "It starts past the tee")
        XCTAssertFalse(CourseGeometry.pointInPolygon(CGPoint(x: 0, y: 418), polygon: strip), "It stops short of the green")
    }

    func testMappedFairwayIsLeftAlone() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 400)]
        let own = box(.fairway, -15, 150, 15, 380).polygon
        XCTAssertNil(CourseGeometry.missingFairway(along: line, mapped: [own]))
        let neighbor = box(.fairway, 45, 100, 75, 380).polygon
        XCTAssertNotNil(CourseGeometry.missingFairway(along: line, mapped: [neighbor]))
        XCTAssertNil(CourseGeometry.missingFairway(along: [.zero, CGPoint(x: 0, y: 90)], mapped: []))
    }

    // MARK: Painted ground

    func testPaintedGroundMatchesTheLies() throws {
        let hole = layout([box(.fairway, -30, 40, 30, 260), box(.green, -15, 285, 15, 315), box(.bunker, 60, 150, 74, 164)])
        let bounds = CGRect(x: -128, y: -352, width: 256, height: 416)
        let image = try GroundPainter.paint(layout: hole, terrain: BunkerTerrain(layout: hole), bounds: bounds)
        XCTAssertEqual(image.pixels.count, image.width * image.height * 4)
        func color(_ x: Double, _ y: Double) -> SIMD3<Double> {
            let point = at(x, y)
            let px = Int((point.x - bounds.minX) / bounds.width * Double(image.width))
            let py = Int((point.y - bounds.minY) / bounds.height * Double(image.height))
            let i = (py * image.width + px) * 4
            return SIMD3(Double(image.pixels[i]), Double(image.pixels[i + 1]), Double(image.pixels[i + 2]))
        }
        let sand = color(67, 157), rough = color(-60, 157)
        XCTAssertGreaterThan(sand.x, sand.y, "Sand is warm")
        XCTAssertGreaterThan(rough.y, rough.x, "Grass is green")
        XCTAssertGreaterThan(color(0, 300).y, rough.y + 40, "The green is brighter than the rough")
        // 10-yard bands: light around each multiple of 20 yards, dark halfway between.
        for yards in stride(from: 60.0, through: 240, by: 20) {
            XCTAssertGreaterThan(color(0, yards).y, color(0, yards - 10).y + 20, "Stripe at \(yards)")
        }
    }

    func testTreesShadeTheGroundBesideThem() {
        let bounds = CGRect(x: 0, y: 0, width: 60, height: 60)
        let empty = BunkerTerrain(layout: layout([]))
        let shade = GroundPainter.shade(trees: [.init(position: SIMD2(30, 30), heightMeters: 15)], terrain: empty, bounds: bounds)
        XCTAssertLessThan(shade.light[30 * shade.width + 30], 0.6)
        XCTAssertEqual(shade.light[30 * shade.width + 5], 1)
        XCTAssertLessThan(shade.light[29 * shade.width + 33], shade.light[31 * shade.width + 27] + 0.001, "It falls away from the sun")
    }

    // MARK: Canopy map

    func testCanopyMapMath() {
        // Spyglass Hill.
        let place = CourseGeometry.LatLon(lat: 36.5857, lon: -121.9533)
        let pixel = CanopyHeight.pixel(place)
        let back = CanopyHeight.location(x: pixel.x, y: pixel.y)
        XCTAssertEqual(back.lat, place.lat, accuracy: 1e-7)
        XCTAssertEqual(back.lon, place.lon, accuracy: 1e-7)
        XCTAssertEqual(CanopyHeight.quadkey(tileX: Int(pixel.x) / 65_536, tileY: Int(pixel.y) / 65_536).count, 9)
        XCTAssertEqual(CanopyHeight.quadkey(tileX: 3, tileY: 5), "000000213")
        XCTAssertEqual(CanopyHeight.metersPerPixel(latitude: 0), 1.194, accuracy: 0.001)
    }

    func testCanopyRowIsUnpacked() throws {
        let heights: [UInt8] = [0, 0, 7, 12, 12, 3, 0, 250, 4, 0]
        var differences = heights
        for i in 1..<heights.count { differences[i] = heights[i] &- heights[i - 1] }
        var packed = [UInt8](repeating: 0, count: 200)
        let size = compression_encode_buffer(&packed, 200, differences, differences.count, nil, COMPRESSION_ZLIB)
        let stream = Data([0x78, 0x9C] + packed.prefix(size))
        XCTAssertEqual(try CanopyHeight.row(from: stream, columns: 0..<10, rowLength: 10), heights)
        XCTAssertEqual(try CanopyHeight.row(from: stream, columns: 3..<8, rowLength: 10), Array(heights[3..<8]))
        XCTAssertThrowsError(try CanopyHeight.row(from: stream, columns: 0..<10, rowLength: 11))
    }

    func testTreeTopsPicksOneTreePerCrown() {
        var raster = CanopyRaster(x: 0, y: 0, width: 40, height: 40, values: Array(repeating: 0, count: 1600))
        raster.values[5 * 40 + 5] = 18
        raster.values[5 * 40 + 8] = 12 // same square, lower
        raster.values[30 * 40 + 30] = 9
        raster.values[20 * 40 + 5] = 3 // brush
        let tops = raster.treeTops(spacing: 10, minHeight: 5, metersPerPixel: 1)
        XCTAssertEqual(tops.map(\.height).sorted(), [9, 18])
    }

    func testCanopyTreesStayOffTheFairwayAndReplaceWoods() throws {
        let json = """
        {"elements":[
        {"type":"way","id":1,"tags":{"golf":"hole","ref":"1","par":"4"},"geometry":[{"lat":40,"lon":-74},{"lat":40.003,"lon":-74}]},
        {"type":"way","id":2,"tags":{"golf":"fairway"},"geometry":[{"lat":40.0008,"lon":-74.0002},{"lat":40.0008,"lon":-73.9998},{"lat":40.0027,"lon":-73.9998},{"lat":40.0027,"lon":-74.0002}]},
        {"type":"way","id":5,"tags":{"landuse":"forest"},"geometry":[{"lat":39.9,"lon":-74.1},{"lat":39.9,"lon":-73.9},{"lat":40.1,"lon":-73.9},{"lat":40.1,"lon":-74.1}]}
        ]}
        """
        let elements = try JSONDecoder().decode(OverpassResponse.self, from: Data(json.utf8)).elements
        let canopy = [
            CanopyTree(location: .init(lat: 40.0015, lon: -74.0006), heightMeters: 21), // beside the fairway
            CanopyTree(location: .init(lat: 40.0015, lon: -74), heightMeters: 14), // on it
            CanopyTree(location: .init(lat: 40.0002, lon: -74.00005), heightMeters: 14), // in front of the tee
            CanopyTree(location: .init(lat: 40.02, lon: -74), heightMeters: 14) // another hole
        ]
        let course = try CourseImporter.buildCourse(osmId: "way/9", name: "T", elements: elements, canopy: canopy)
        let features = course.holes[0].features
        XCTAssertEqual(features.filter { $0.kind == .tree }.map(\.heightMeters), [21])
        XCTAssertTrue(features.allSatisfy { $0.kind != .woods })
        XCTAssertEqual(course.hasCanopyTrees, true)
        XCTAssertEqual(HoleLayout(hole: course.holes[0]).trees.first?.heightMeters, 21)
        XCTAssertEqual(try JSONDecoder().decode(Course.self, from: JSONEncoder().encode(course)), course)
    }
}
