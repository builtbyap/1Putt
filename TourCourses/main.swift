import CoreGraphics
import Foundation

// Turns the downloads listed in plan.json into the course files the app ships with.
// It is compiled together with the app's own importer, so a shipped course is the same
// as one the app would download. Run it through build.py.

struct Plan: Codable {
    var file: String
    var osmId: String
    var name: String
    var raw: String
    /// The `golf=hole` ways to keep, by OpenStreetMap id.
    var holes: [HoleWay]

    struct HoleWay: Codable {
        var id: Int64
        var number: Int
        var par: Int
        /// The tee to play from, when the mapped line starts at a forward one.
        var tee: OverpassPoint?
    }
}

struct SavedTree: Codable {
    var lat: Double
    var lon: Double
    var height: Double
}

func rounded(_ value: Double, _ step: Double) -> Double { (value * step).rounded() / step }
func rounded(_ point: CGPoint, _ step: Double) -> CGPoint {
    CGPoint(x: rounded(point.x, step), y: rounded(point.y, step))
}

func canopy(for plan: Plan, elements: [OverpassElement], work: URL) async throws -> [CanopyTree] {
    let saved = work.appendingPathComponent("canopy/\(plan.file).json")
    if let data = try? Data(contentsOf: saved) {
        return try JSONDecoder().decode([SavedTree].self, from: data)
            .map { CanopyTree(location: .init(lat: $0.lat, lon: $0.lon), heightMeters: $0.height) }
    }
    // Only the holes being kept: a resort can hold several courses.
    let points = elements.filter { $0.tags?["golf"] == "hole" }.flatMap { $0.geometry ?? [] }
        .map { CourseGeometry.LatLon(lat: $0.lat, lon: $0.lon) }
    let trees = try await CanopyHeight.trees(
        around: points, margin: CourseGeometry.canopyYards * CourseGeometry.metersPerYard
    )
    try JSONEncoder().encode(trees.map { SavedTree(lat: $0.location.lat, lon: $0.location.lon, height: $0.heightMeters) })
        .write(to: saved)
    return trees
}

let work = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let plans = try JSONDecoder().decode([Plan].self, from: Data(contentsOf: work.appendingPathComponent("plan.json")))
try FileManager.default.createDirectory(at: work.appendingPathComponent("canopy"), withIntermediateDirectories: true)
var failures = 0

for plan in plans {
    let data = try Data(contentsOf: work.appendingPathComponent(plan.raw))
    let kept = Dictionary(uniqueKeysWithValues: plan.holes.map { ($0.id, $0) })
    let elements = try JSONDecoder().decode(OverpassResponse.self, from: data).elements.compactMap { element -> OverpassElement? in
        guard element.type == "way", element.tags?["golf"] == "hole" else { return element }
        guard let hole = kept[element.id] else { return nil }
        var element = element
        element.tags?["ref"] = String(hole.number)
        element.tags?["par"] = String(hole.par)
        if let tee = hole.tee { element.geometry?[0] = tee }
        return element
    }
    var trees: [CanopyTree]?
    for attempt in 1...4 where trees == nil {
        do { trees = try await canopy(for: plan, elements: elements, work: work) } catch {
            print("  \(plan.file): canopy attempt \(attempt) failed: \(error)")
            try await Task.sleep(for: .seconds(3 * attempt))
        }
    }
    var course = try CourseImporter.buildCourse(osmId: plan.osmId, name: plan.name, elements: elements, canopy: trees)
    // An inch for outlines and three for trees is finer than the map itself.
    for hole in course.holes.indices {
        course.holes[hole].tee = rounded(course.holes[hole].tee, 100)
        course.holes[hole].pin = rounded(course.holes[hole].pin, 100)
        for index in course.holes[hole].features.indices {
            let step: Double = course.holes[hole].features[index].kind == .tree ? 10 : 50
            course.holes[hole].features[index].polygon = course.holes[hole].features[index].polygon.map { rounded($0, step) }
        }
    }
    guard CourseImporter.isMapped(course), course.holes.count == 18 else {
        let bare = course.holes.filter { hole in !hole.features.contains { $0.kind == .green } }.map(\.number)
        print("FAIL \(plan.file): \(course.holes.count) holes, without a green: \(bare)")
        failures += 1
        continue
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let packed = try (encoder.encode(course) as NSData).compressed(using: .lzma) as Data
    try packed.write(to: output.appendingPathComponent("\(plan.file).course"))
    let features = course.holes.flatMap(\.features)
    func count(_ kind: Feature.Kind) -> Int { features.filter { $0.kind == kind }.count }
    print("ok \(plan.file): \(packed.count / 1024) KB, trees \(count(.tree)), fairways \(count(.fairway)), bunkers \(count(.bunker)), water \(count(.water)), canopy \(course.hasCanopyTrees == true)")
    fflush(stdout)
}
print("finished, \(failures) failed")
