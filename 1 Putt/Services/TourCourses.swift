import CoreGraphics
import Foundation

/// A PGA Tour course that ships inside the app.
nonisolated struct TourCourse: Codable, Equatable, Identifiable, Sendable {
    /// The golf course on OpenStreetMap, the same id a search returns.
    var osmId: String
    var name: String
    /// City and state or country.
    var place: String
    /// The tournament played there.
    var event: String
    var latitude: Double
    var longitude: Double
    /// Name of the course file, without its extension.
    var file: String

    var id: String { osmId }

    var summary: CourseSummary? {
        let parts = osmId.split(separator: "/")
        guard parts.count == 2, let number = Int64(parts[1]) else { return nil }
        return CourseSummary(
            osmType: String(parts[0]), osmNumericId: number, name: name,
            latitude: latitude, longitude: longitude, distanceMeters: nil
        )
    }

    func matches(_ search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { word in
            [name, place, event].contains { $0.localizedStandardContains(word) }
        }
    }
}

/// Reads the bundled courses. They need no network and no location. The holes, their order and
/// their pars were checked against the PGA Tour's scorecards.
///
/// `TourCourses.json` lists them, and each course is a `Course` in JSON, packed with LZMA.
/// Both are made by `TourCourses/build.py`.
nonisolated enum TourCourses {
    static let all: [TourCourse] = {
        guard let url = Bundle.main.url(forResource: "TourCourses", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([TourCourse].self, from: data) else { return [] }
        return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    static func listing(osmId: String) -> TourCourse? {
        all.first { $0.osmId == osmId }
    }

    static func course(osmId: String) -> Course? {
        guard let listing = listing(osmId: osmId),
              let url = Bundle.main.url(forResource: listing.file, withExtension: "course"),
              let packed = try? Data(contentsOf: url),
              var course = try? unpack(packed) else { return nil }
        // The packed holes don't carry the course's place. The listing does.
        course.latitude = listing.latitude
        course.longitude = listing.longitude
        return course
    }

    static func unpack(_ packed: Data) throws -> Course {
        let data = try (packed as NSData).decompressed(using: .lzma) as Data
        return try JSONDecoder().decode(Course.self, from: data)
    }
}
