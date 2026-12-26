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

    func testPaintMapMarksRoughAndTheCutSurfaces() throws {
        let hole = layout([
            box(.fairway, -20, 40, 20, 250),
            box(.green, -15, 285, 15, 315),
            box(.tee, -8, -6, 8, 6),
            box(.bunker, 30, 150, 44, 164),
            box(.water, -50, 150, -36, 164)
        ])
        let bounds = CGRect(x: -128, y: -352, width: 256, height: 416)
        let image = try GroundPainter.surfaces(layout: hole, bounds: bounds, course: hole.holeBounds)
        let paint = RoughScatter.PaintMap(image: image, bounds: bounds)
        func sample(_ x: Double, _ y: Double) -> (fairway: UInt8, firstCut: UInt8, painted: UInt8) {
            let point = at(x, y)
            return paint.sample(atX: Float(point.x), z: Float(point.y))
        }
        XCTAssertGreaterThan(sample(0, 120).fairway, 200)
        XCTAssertGreaterThan(sample(0, 0).fairway, 200, "The tee uses the fairway weight")
        XCTAssertGreaterThan(sample(0, 300).painted, 200)
        XCTAssertGreaterThan(sample(37, 157).painted, 200)
        XCTAssertGreaterThan(sample(-43, 157).painted, 200)
        XCTAssertLessThan(sample(-40, 120).fairway, 20)
        XCTAssertLessThan(sample(-40, 120).firstCut, 20)
        let edge = at(20, 120)
        XCTAssertGreaterThan(paint.sample(atX: Float(edge.x) + 0.4, z: Float(edge.y)).firstCut, 200)
        XCTAssertFalse(paint.clearOfCuts(atX: Float(edge.x) + 0.4, z: Float(edge.y)))
        XCTAssertTrue(paint.clearOfCuts(atX: Float(edge.x) + 2.5, z: Float(edge.y)))
        XCTAssertEqual(hole.lie(at: at(21, 120)), .firstCut)
    }

    func testRoughTuftsStayPutAndRespectTheCap() throws {
        let hole = layout([box(.fairway, -20, 40, 20, 250), box(.green, -15, 285, 15, 315)])
        let bounds = CGRect(x: -128, y: -352, width: 256, height: 416)
        let image = try GroundPainter.surfaces(layout: hole, bounds: bounds, course: hole.holeBounds)
        let paint = RoughScatter.PaintMap(image: image, bounds: bounds)
        let ball = SIMD2<Float>(Float(at(-40, 120).x), Float(at(-40, 120).y))
        let first = RoughScatter.tufts(paint: paint, ball: ball, camera: ball)
        let again = RoughScatter.tufts(paint: paint, ball: ball, camera: ball)
        XCTAssertEqual(first, again)
        XCTAssertFalse(first.isEmpty)
        XCTAssertLessThanOrEqual(first.count, RoughScatter.cap)
        for tuft in first {
            XCTAssertTrue(paint.isRough(atX: tuft.x, z: tuft.z))
            XCTAssertTrue(paint.clearOfCuts(atX: tuft.x, z: tuft.z))
            XCTAssertTrue(RoughScatter.scaleRange.contains(tuft.scale))
        }
        let ring = RoughScatter.lieRing(around: ball)
        XCTAssertTrue((3...5).contains(ring.count))
        for tuft in ring {
            let distance = simd_distance(SIMD2(tuft.x, tuft.z), ball)
            XCTAssertGreaterThanOrEqual(distance, RoughScatter.lieRingInner - 0.001)
            XCTAssertLessThanOrEqual(distance, RoughScatter.lieRingOuter + 0.001)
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
        XCTAssertEqual(course.latitude ?? 0, 40, accuracy: 0.001)
        XCTAssertEqual(course.longitude ?? 0, -74, accuracy: 0.001)
        XCTAssertEqual(HoleLayout(hole: course.holes[0]).trees.first?.heightMeters, 21)
        XCTAssertEqual(try JSONDecoder().decode(Course.self, from: JSONEncoder().encode(course)), course)
    }

    func testTreesFollowTheCourseArea() {
        XCTAssertEqual(CourseTrees.mix(latitude: 36.56496, longitude: -121.93932), [.montereyCypress, .montereyCypress, .loblollyPine])
        XCTAssertEqual(CourseTrees.mix(latitude: 33.4998, longitude: -82.02391), [.loblollyPine, .loblollyPine, .liveOak])
        XCTAssertEqual(CourseTrees.mix(latitude: 30.19711, longitude: -81.39325), [.sabalPalm, .sabalPalm, .liveOak, .loblollyPine])
        XCTAssertEqual(CourseTrees.mix(latitude: 33.64012, longitude: -111.91505), [.sabalPalm])
        XCTAssertEqual(CourseTrees.mix(latitude: 40.74939, longitude: -73.44546), [.sugarMaple])
        XCTAssertEqual(CourseTrees.mix(latitude: 52.55848, longitude: -8.7744), [.sugarMaple])
        XCTAssertEqual(CourseTrees.mix(latitude: 21.00474, longitude: -156.64083), [.sabalPalm])
        XCTAssertEqual(CourseTrees.mix(latitude: 32.26116, longitude: -64.87317), [.sabalPalm])
        XCTAssertTrue(CourseTrees.showsSpanishMoss(latitude: 32.12986, longitude: -80.80869))
        XCTAssertFalse(CourseTrees.showsSpanishMoss(latitude: 33.4998, longitude: -82.02391))
        let first = CourseTrees.kind(index: 4, seed: "pebble#1", latitude: 36.56, longitude: -121.94)
        XCTAssertEqual(first, CourseTrees.kind(index: 4, seed: "pebble#1", latitude: 36.56, longitude: -121.94))
        XCTAssertTrue(CourseTrees.mix(latitude: 36.56, longitude: -121.94).contains(first))
        for listing in TourCourses.all {
            XCTAssertFalse(CourseTrees.mix(latitude: listing.latitude, longitude: listing.longitude).isEmpty, listing.name)
        }
    }

    func testBundledTreeModelsLoad() throws {
        for kind in TreeKind.allCases {
            let parts = try GLBAsset.loadParts(kind.resourceName)
            XCTAssertGreaterThanOrEqual(parts.count, 2, kind.rawValue)
            XCTAssertTrue(parts.contains { !$0.cutout }, kind.rawValue)
            XCTAssertTrue(parts.contains { $0.cutout }, kind.rawValue)
            XCTAssertGreaterThan(parts.map(\.positions.count).reduce(0, +), 500, kind.rawValue)
            let leaves = try XCTUnwrap(parts.first { $0.cutout })
            let middle = PineForest.thinned(leaves.indices, keepEvery: 3)
            if PineForest.isCardMesh(leaves.indices) {
                XCTAssertLessThan(middle.count, leaves.indices.count, kind.rawValue)
            } else {
                XCTAssertEqual(middle.count, leaves.indices.count, kind.rawValue)
            }
            XCTAssertFalse(middle.isEmpty, kind.rawValue)
        }
    }

    func testLeafMasksKeepTheCrownAndDropTheHoles() throws {
        for kind in TreeKind.allCases {
            let leaves = try XCTUnwrap(try GLBAsset.loadParts(kind.resourceName).first { $0.cutout })
            let mask = try XCTUnwrap(PineForest.leafMask(from: leaves.image))
            XCTAssertEqual(mask.bitsPerPixel, 8, kind.rawValue)
            let pixels = gray(mask)
            XCTAssertTrue(pixels.contains { $0 < 16 }, "\(kind.rawValue) mask needs holes")
            XCTAssertTrue(pixels.contains { $0 > 240 }, "\(kind.rawValue) mask needs the leaf")
        }
    }

    func testTeeBoxesKeepTheStartAndFollowTheOutline() throws {
        let near = box(.tee, -6, -8, 6, 10)
        let far = box(.tee, -8, 270, 8, 290)
        let hole = layout([near, far, box(.green, -15, 285, 15, 315)])
        let boxes = TeeBoxShape.boxes(for: hole)
        XCTAssertEqual(boxes.count, 1)
        XCTAssertTrue(TeeBoxShape.belongs(
            near.polygon.map { let point = HoleLayout.world($0); return CGPoint(x: point.x, y: point.y) },
            tee: CGPoint(x: hole.tee.x, y: hole.tee.y),
            pin: CGPoint(x: hole.pin.x, y: hole.pin.y)
        ))
        XCTAssertFalse(TeeBoxShape.belongs(
            far.polygon.map { let point = HoleLayout.world($0); return CGPoint(x: point.x, y: point.y) },
            tee: CGPoint(x: hole.tee.x, y: hole.tee.y),
            pin: CGPoint(x: hole.pin.x, y: hole.pin.y)
        ))

        let bare = layout([box(.green, -15, 285, 15, 315)])
        let fallback = TeeBoxShape.boxes(for: bare)
        XCTAssertEqual(fallback.count, 1)
        XCTAssertTrue(CourseGeometry.pointInPolygon(CGPoint(x: bare.tee.x, y: bare.tee.y), polygon: fallback[0]))
        XCTAssertEqual(TeeBoxShape.standingOffset(at: bare.tee, boxes: fallback), TeeBoxShape.rise + TeeBoxShape.surfaceLift)

        let polygon = near.polygon.map { yard -> CGPoint in
            let point = HoleLayout.world(yard)
            return CGPoint(x: point.x, y: point.y)
        }
        let model = try GLBAsset.load("tee_box")
        let radii = TeeBoxShape.outlineRadii(positions: model.positions)
        XCTAssertGreaterThan(radii.min() ?? 0, 6)
        XCTAssertGreaterThan(radii.max() ?? 0, 10)
        let center = CourseGeometry.centroid(of: polygon)
        let tee = CGPoint(x: hole.tee.x, y: hole.tee.y)
        let pin = CGPoint(x: hole.pin.x, y: hole.pin.y)
        let turn = TeeBoxShape.turn(for: polygon, tee: tee, pin: pin)
        let middle = TeeBoxShape.place(
            SIMD3(Float(TeeBoxShape.center.x), 0, Float(TeeBoxShape.center.y)),
            turn: turn, polygon: polygon, center: center, radii: radii
        )
        XCTAssertEqual(Double(middle.x), Double(center.x), accuracy: 0.05)
        XCTAssertEqual(Double(middle.y), Double(center.y), accuracy: 0.05)

        let edgeAngle = Double.pi / 2
        let edgeRadius = TeeBoxShape.outlineRadius(angle: edgeAngle, radii: radii)
        let edge = TeeBoxShape.place(
            SIMD3(
                Float(TeeBoxShape.center.x + cos(edgeAngle) * edgeRadius),
                0,
                Float(TeeBoxShape.center.y + sin(edgeAngle) * edgeRadius)
            ),
            turn: turn, polygon: polygon, center: center, radii: radii
        )
        XCTAssertEqual(
            CourseGeometry.distance(CGPoint(x: Double(edge.x), y: Double(edge.y)), toPolygon: polygon),
            0, accuracy: 0.45
        )
        let top = TeeBoxShape.height(modelY: TeeBoxShape.rise, ground: 0)
        XCTAssertEqual(top, TeeBoxShape.rise + TeeBoxShape.surfaceLift, accuracy: 0.0001)
        XCTAssertGreaterThan(top, 0.3)
    }

    func testGreenModelFollowsTheMappedOutlineAndRise() throws {
        let polygon = box(.green, -15, 285, 15, 315).polygon.map { yard -> CGPoint in
            let point = HoleLayout.world(yard)
            return CGPoint(x: point.x, y: point.y)
        }
        let hole = layout([box(.green, -15, 285, 15, 315)])
        let model = try GLBAsset.load("green")
        let radii = GreenShape.outlineRadii(positions: model.positions)
        XCTAssertGreaterThan(radii.min() ?? 0, 14)
        XCTAssertLessThan(radii.max() ?? 0, 20)
        let center = CourseGeometry.centroid(of: polygon)
        let tee = CGPoint(x: hole.tee.x, y: hole.tee.y)
        let pin = CGPoint(x: hole.pin.x, y: hole.pin.y)
        let turn = GreenShape.turn(tee: tee, pin: pin)
        let middle = GreenShape.place(
            SIMD3(Float(GreenShape.center.x), 0.4, Float(GreenShape.center.y)),
            turn: turn, polygon: polygon, center: center, radii: radii
        )
        XCTAssertEqual(Double(middle.x), Double(center.x), accuracy: 0.08)
        XCTAssertEqual(Double(middle.y), Double(center.y), accuracy: 0.08)

        let edgeAngle = Double.pi / 2
        let edgeRadius = GreenShape.outlineRadius(angle: edgeAngle, radii: radii)
        let edge = GreenShape.place(
            SIMD3(
                Float(GreenShape.center.x + cos(edgeAngle) * edgeRadius),
                0,
                Float(GreenShape.center.y + sin(edgeAngle) * edgeRadius)
            ),
            turn: turn, polygon: polygon, center: center, radii: radii
        )
        XCTAssertEqual(
            CourseGeometry.distance(CGPoint(x: Double(edge.x), y: Double(edge.y)), toPolygon: polygon),
            0, accuracy: 0.6
        )
        // The low front of the model faces the tee, which is +z from this green.
        XCTAssertGreaterThan(Double(edge.y), Double(center.y))

        let prepared = try XCTUnwrap(GreenModel.prepared(for: hole, terrain: BunkerTerrain(layout: hole)))
        let pinHeight = try XCTUnwrap(prepared.surface.height(atX: Float(pin.x), z: Float(pin.y)))
        XCTAssertGreaterThan(pinHeight, 0.15)
        XCTAssertLessThan(pinHeight, 1.1)
        XCTAssertNil(prepared.surface.height(atX: 0, z: 0))
        let mask = try XCTUnwrap(GreenModel.puttingMask(from: model.images[0]))
        XCTAssertEqual(mask.width, model.images[0].width)

        let bounds = CGRect(x: -128, y: -352, width: 256, height: 416)
        let paint = try GroundPainter.surfaces(layout: hole, bounds: bounds, course: hole.holeBounds)
        let greens = GroundPainter.greenMask(layout: hole, bounds: bounds, width: paint.width, height: paint.height)
        let onGreen = at(0, 300)
        let px = Int((onGreen.x - bounds.minX) / bounds.width * Double(greens.width))
        let py = Int((onGreen.y - bounds.minY) / bounds.height * Double(greens.height))
        XCTAssertGreaterThan(greens.pixels[(py * greens.width + px) * 4], 200)
        let teePixel = at(0, 0)
        let tx = Int((teePixel.x - bounds.minX) / bounds.width * Double(greens.width))
        let ty = Int((teePixel.y - bounds.minY) / bounds.height * Double(greens.height))
        XCTAssertEqual(greens.pixels[(ty * greens.width + tx) * 4], 0)
    }

    func testBundledGrassTilesAndBunkerModelsLoad() throws {
        for tile in ["fairway_tile_1", "rough_tile_1", "green_tile"] {
            let model = try GLBAsset.load(tile)
            XCTAssertGreaterThanOrEqual(model.images.count, 2, tile)
            XCTAssertGreaterThan(model.images[0].width, 64, tile)
        }
        let bunker = try GLBAsset.load("bunker_1")
        XCTAssertGreaterThanOrEqual(bunker.images.count, 2)
        XCTAssertFalse(bunker.positions.isEmpty)
        XCTAssertEqual(bunker.uvs.count, bunker.positions.count)
        let tuft = try GLBAsset.load("rough_tuft_1")
        XCTAssertFalse(tuft.images.isEmpty)
        XCTAssertGreaterThan(tuft.positions.count, 100)
        let tee = try GLBAsset.load("tee_box")
        XCTAssertGreaterThanOrEqual(tee.images.count, 2)
        XCTAssertGreaterThan(tee.positions.count, 1000)
        XCTAssertEqual(tee.uvs.count, tee.positions.count)
        XCTAssertEqual(tee.positions.map(\.y).max() ?? 0, TeeBoxShape.rise, accuracy: 0.01)
        let green = try GLBAsset.load("green")
        XCTAssertGreaterThanOrEqual(green.images.count, 2)
        XCTAssertGreaterThan(green.positions.count, 1000)
        XCTAssertEqual(green.uvs.count, green.positions.count)
        XCTAssertGreaterThan(green.positions.map(\.y).max() ?? 0, 0.8)
    }

    func testBunkerGrassMaskKeepsSandAndReplacesTheCollar() throws {
        let color = try GLBAsset.image("bunker_1", index: 0)
        let mask = try XCTUnwrap(BunkerSurface.grassMask(from: color))
        XCTAssertEqual(mask.width, color.width)
        XCTAssertEqual(mask.height, color.height)
        let source = rgba(color)
        let marked = rgba(mask)
        var grass = 0, sand = 0
        for y in stride(from: 8, to: color.height, by: 32) {
            for x in stride(from: 8, to: color.width, by: 32) {
                let index = (y * color.width + x) * 4
                let red = Int(source[index]), green = Int(source[index + 1])
                if green > red + 20 {
                    grass += 1
                    XCTAssertGreaterThan(marked[index], 235, "Grass at \(x),\(y) stays in the collar mask")
                } else if red > green + 10 {
                    sand += 1
                    XCTAssertLessThan(marked[index], 20, "Sand at \(x),\(y) stays sand")
                }
            }
        }
        XCTAssertGreaterThan(grass, 20)
        XCTAssertGreaterThan(sand, 20)
    }

    private func gray(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    private func rgba(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }
}
