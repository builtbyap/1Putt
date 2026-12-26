import CoreGraphics
import Foundation

nonisolated struct Course: Codable, Equatable, Hashable, Identifiable {
    var osmId: String
    var name: String
    var holes: [Hole]
    /// True when trees came from the canopy map, false when it couldn't be read, and nil for
    /// courses saved before the app looked.
    var hasCanopyTrees: Bool?
    /// Where the course is, so its trees match the area. Nil on courses saved before this was kept.
    var latitude: Double? = nil
    var longitude: Double? = nil

    var id: String { osmId }
}

nonisolated struct Hole: Codable, Equatable, Hashable, Identifiable {
    var number: Int
    var par: Int
    var tee: CGPoint
    var pin: CGPoint
    var features: [Feature]

    var id: Int { number }
}

nonisolated struct Feature: Codable, Equatable, Hashable {
    enum Kind: String, Codable, Hashable {
        case rough
        case fairway
        case water
        case bunker
        case tee
        case green
        /// A single mapped tree. Its polygon holds one point.
        case tree
        /// A wood or forest outline.
        case woods
    }

    var kind: Kind
    var polygon: [CGPoint]
    /// Trees only, when the height is known.
    var heightMeters: Double?
}

nonisolated struct CourseSummary: Identifiable, Equatable {
    var osmType: String
    var osmNumericId: Int64
    var name: String
    var latitude: Double
    var longitude: Double
    var distanceMeters: Double?

    var id: String { "\(osmType)/\(osmNumericId)" }
    var osmId: String { id }
}
