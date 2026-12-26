import Foundation

/// The look the course template uses: parkland, links, desert or tropical.
/// The choice follows the template's own regions, then the courses whose ground
/// the template would miss because a packed map has no coastline.
nonisolated enum CourseEnvironment {
    static func style(for course: Course) -> CourseStyle {
        let place = CourseTrees.coordinate(of: course)
        return style(
            latitude: place?.latitude,
            longitude: place?.longitude,
            name: course.name
        )
    }

    static func style(latitude: Double?, longitude: Double?, name: String = "") -> CourseStyle {
        if isLinks(name: name) { return .links }
        guard let latitude, let longitude else { return .parkland }

        if isDesert(latitude: latitude, longitude: longitude, name: name) { return .desert }
        if isTropical(latitude: latitude, longitude: longitude) { return .tropical }
        if isCoolCoastalLinks(latitude: latitude, longitude: longitude, name: name) { return .links }
        return .parkland
    }

    /// Same desert boxes the course template uses, plus the desert courses just outside them.
    private static func isDesert(latitude: Double, longitude: Double, name: String) -> Bool {
        let boxes: [(Double, Double, Double, Double)] = [
            (-117, 27, -106, 37),
            (-17, 16, 34, 31.5),
            (34, 12.5, 60, 32.5),
            (60, 24, 73, 30),
            (119, -31, 141, -20.5),
            (-71, -28, -68, -17),
            (14, -29, 20, -20),
        ]
        if boxes.contains(where: { west, south, east, north in
            longitude >= west && longitude <= east && latitude >= south && latitude <= north
        }) {
            return true
        }
        // Black Desert sits just north of the template's Southwest box.
        if latitude > 36.8, latitude < 37.5, longitude > -114.1, longitude < -113.2 { return true }
        let desertName = name.localizedCaseInsensitiveContains("desert")
            || name.localizedCaseInsensitiveContains("summerlin")
            || name.localizedCaseInsensitiveContains("scottsdale")
        return desertName
    }

    /// Template tropical latitudes, south Florida, and the palm coasts just outside those boxes.
    private static func isTropical(latitude: Double, longitude: Double) -> Bool {
        if abs(latitude) < 24.5 { return true }
        if longitude >= -83.2, longitude <= -79.8, latitude >= 24, latitude <= 28.6 { return true }
        // Bahamas
        if latitude > 23.5, latitude < 27.5, longitude > -80.2, longitude < -72.5 { return true }
        // Bermuda
        if latitude > 32, latitude < 32.6, longitude > -65.1, longitude < -64.6 { return true }
        return false
    }

    private static func isLinks(name: String) -> Bool {
        let links = [
            "pebble beach", "spyglass", "shinnecock", "renaissance",
            "birkdale", "st andrews", "portrush", "troon",
        ]
        return links.contains { name.localizedCaseInsensitiveContains($0) }
    }

    /// Cool coastal ground the template calls links when a coastline is on the map.
    private static func isCoolCoastalLinks(latitude: Double, longitude: Double, name: String) -> Bool {
        guard latitude > 42, latitude < 63 else { return false }
        if name.localizedCaseInsensitiveContains("links") { return true }
        // Scotland, northern England and the north of Ireland, where the template expects links.
        let britain = longitude > -8.5 && longitude < 1.5 && latitude > 53 && latitude < 59
        return britain
    }
}
