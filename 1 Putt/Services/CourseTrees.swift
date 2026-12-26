import Foundation

/// The tree models, and which of them belong on a course.
nonisolated enum TreeKind: String, CaseIterable, Sendable {
    case liveOak
    case loblollyPine
    case montereyCypress
    case sabalPalm
    case sugarMaple

    /// The bundled model. Each species also ships a matching `_1` copy.
    var resourceName: String {
        switch self {
        case .liveOak: "tree_live_oak_1"
        case .loblollyPine: "tree_loblolly_pine_1"
        case .montereyCypress: "tree_monterey_cypress_1"
        case .sabalPalm: "tree_sabal_palm_1"
        case .sugarMaple: "tree_sugar_maple_1"
        }
    }

    /// Height of the model, in its own meters.
    var modelHeight: Double {
        switch self {
        case .liveOak: 12.17
        case .loblollyPine: 25.70
        case .montereyCypress: 14.07
        case .sabalPalm: 14.05
        case .sugarMaple: 18.98
        }
    }

    /// Half the model's widest spread, in its own meters.
    var modelRadius: Double {
        switch self {
        case .liveOak: 14.62
        case .loblollyPine: 5.40
        case .montereyCypress: 9.20
        case .sabalPalm: 3.40
        case .sugarMaple: 8.50
        }
    }
}

/// Picks trees for the ground a course sits on.
nonisolated enum CourseTrees {
    /// Where the course is. Tour courses carry it on the listing even when an older file does not.
    static func coordinate(of course: Course) -> (latitude: Double, longitude: Double)? {
        if let latitude = course.latitude, let longitude = course.longitude {
            return (latitude, longitude)
        }
        if let listing = TourCourses.listing(osmId: course.osmId) {
            return (listing.latitude, listing.longitude)
        }
        return nil
    }

    /// Species that grow, or are planted, in this area. A course can hold more than one.
    static func mix(latitude: Double?, longitude: Double?) -> [TreeKind] {
        guard let latitude, let longitude else { return [.sugarMaple] }
        // Hawaii, the Caribbean, Mexico and Bermuda: palms.
        if latitude > 17, latitude < 24, longitude > -161, longitude < -154 { return [.sabalPalm] }
        if latitude > 17, latitude < 28, longitude > -107, longitude < -64 { return [.sabalPalm] }
        // Bahamas and Bermuda sit east of Florida.
        if latitude > 24, latitude < 33.5, longitude > -80, longitude < -64 { return [.sabalPalm] }
        // Florida and the Gulf coast.
        if latitude > 24, latitude < 31.2, longitude > -98, longitude < -79.8 {
            return [.sabalPalm, .sabalPalm, .liveOak, .loblollyPine]
        }
        // Desert courses in the Southwest are planted with palms.
        if latitude > 31, latitude < 38.5, longitude > -117.2, longitude < -109 {
            return [.sabalPalm]
        }
        // Monterey peninsula and the California coast.
        if latitude > 32.4, latitude < 38.8, longitude > -124.6, longitude < -117.2 {
            return [.montereyCypress, .montereyCypress, .loblollyPine]
        }
        // California inland, where live oaks stand without Spanish moss.
        if latitude > 32.4, latitude < 42, longitude > -124.6, longitude < -114 {
            return latitude > 39.2 ? [.loblollyPine] : [.liveOak, .liveOak, .sugarMaple]
        }
        // Southeast pine woods, with live oaks and, nearer the water, palms.
        if latitude > 30.5, latitude < 37.6, longitude > -95, longitude < -75.4 {
            if longitude > -82.2, latitude < 33.2 {
                return [.liveOak, .liveOak, .sabalPalm, .loblollyPine]
            }
            return [.loblollyPine, .loblollyPine, .liveOak]
        }
        // Southern plains and the lower Mississippi, still oak and pine country.
        if latitude > 28, latitude < 37.6, longitude > -102, longitude < -75.4 {
            return [.loblollyPine, .liveOak]
        }
        // Mountain west: the pine is the conifer on hand.
        if latitude > 31, latitude < 49, longitude > -125, longitude < -102 {
            return [.loblollyPine]
        }
        // Japan, temperate and planted with broadleaf trees and pines.
        if latitude > 30, latitude < 46, longitude > 129, longitude < 146 {
            return [.sugarMaple, .loblollyPine]
        }
        // Northeast, Midwest, Canada, and the broadleaf courses of Britain, Ireland and France.
        return [.sugarMaple]
    }

    /// Spanish moss hangs on live oaks of the coastal Southeast.
    static func showsSpanishMoss(latitude: Double?, longitude: Double?) -> Bool {
        guard let latitude, let longitude else { return false }
        return latitude > 24.5 && latitude < 32.6 && longitude > -92 && longitude < -79.4
    }

    /// The same tree gets the same kind every time the hole is built.
    static func kind(index: Int, seed: String, latitude: Double?, longitude: Double?) -> TreeKind {
        let choices = mix(latitude: latitude, longitude: longitude)
        var random = SeededRandom(text: seed + "-kind")
        if index > 0 {
            for _ in 0..<index { _ = random.next() }
        }
        return choices[Int(random.next() % UInt64(choices.count))]
    }

    /// Crown width once the model is scaled to this tree's height.
    static func crownMeters(kind: TreeKind, height: Double) -> Double {
        kind.modelRadius * 2 * height / kind.modelHeight
    }
}
