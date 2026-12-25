import CoreGraphics
import XCTest
@testable import __Putt

final class PolygonTriangulatorTests: XCTestCase {
    private let square = [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 4), CGPoint(x: 0, y: 4)]
    /// An L shape with one reflex corner. Area 12.
    private let concave = [
        CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 2),
        CGPoint(x: 2, y: 2), CGPoint(x: 2, y: 4), CGPoint(x: 0, y: 4)
    ]

    func testConvex() { check(square, area: 16, triangles: 2) }

    func testConcave() {
        check(concave, area: 12, triangles: 4)
        // The notch must stay empty.
        XCTAssertFalse(covers(concave, CGPoint(x: 3, y: 3)))
        XCTAssertTrue(covers(concave, CGPoint(x: 1, y: 3)))
    }

    func testClockwiseGivesTheSameCounterClockwiseResult() {
        check(square.reversed(), area: 16, triangles: 2)
        check(concave.reversed(), area: 12, triangles: 4)
    }

    func testClosedRingAndStraightPoints() {
        let ring = [
            CGPoint(x: 0, y: 0), CGPoint(x: 2, y: 0), CGPoint(x: 4, y: 0),
            CGPoint(x: 4, y: 4), CGPoint(x: 0, y: 4), CGPoint(x: 0, y: 0)
        ]
        check(ring, area: 16, triangles: 2)
    }

    func testDegenerateInputIsEmpty() {
        XCTAssertTrue(PolygonTriangulator.triangulate([]).indices.isEmpty)
        XCTAssertTrue(PolygonTriangulator.triangulate([.zero, CGPoint(x: 1, y: 1)]).indices.isEmpty)
        let line = (0..<5).map { CGPoint(x: Double($0), y: 0) }
        XCTAssertTrue(PolygonTriangulator.triangulate(line).indices.isEmpty)
    }

    func testSelfTouchingOutlineFinishes() {
        let bowtie = [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 4), CGPoint(x: 4, y: 0), CGPoint(x: 0, y: 4)]
        XCTAssertEqual(PolygonTriangulator.triangulate(bowtie).indices.count % 3, 0)
    }

    func testManySidedStar() {
        let star = (0..<200).map { index -> CGPoint in
            let radius = index % 2 == 0 ? 10.0 : 4.0
            let angle = Double(index) / 200 * 2 * .pi
            return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
        }
        check(star, area: abs(PolygonTriangulator.signedArea(star)), triangles: 198)
    }

    private func check(_ polygon: [CGPoint], area: Double, triangles: Int, file: StaticString = #filePath, line: UInt = #line) {
        let result = PolygonTriangulator.triangulate(polygon)
        XCTAssertEqual(result.indices.count, triangles * 3, file: file, line: line)
        var total = 0.0
        for start in stride(from: 0, to: result.indices.count, by: 3) {
            let corners = result.indices[start..<start + 3].map { result.points[$0] }
            let signed = PolygonTriangulator.signedArea(corners)
            XCTAssertGreaterThan(signed, 0, "Every triangle is counter-clockwise", file: file, line: line)
            total += signed
        }
        XCTAssertEqual(total, area, accuracy: 1e-6, file: file, line: line)
    }

    private func covers(_ polygon: [CGPoint], _ point: CGPoint) -> Bool {
        let result = PolygonTriangulator.triangulate(polygon)
        return stride(from: 0, to: result.indices.count, by: 3).contains { start in
            CourseGeometry.pointInPolygon(point, polygon: result.indices[start..<start + 3].map { result.points[$0] })
        }
    }
}
