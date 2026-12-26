import CoreGraphics
import Foundation

/// Turns a mapped hole into the GeoJSON the course template reads.
/// Packed courses keep each hole in its own yard frame, with the tee at the origin
/// and the green ahead. The template needs that same hole as longitude and latitude,
/// so the frame is placed at the course and pointed north.
nonisolated enum CourseMapExport {
    /// Meters per degree, matching the projection inside `course.html`.
    static let metersPerDegreeLon = 111_320.0
    static let metersPerDegreeLat = 110_574.0

    struct Origin: Equatable {
        var latitude: Double
        var longitude: Double
    }

    /// Where this course sits. A course with no saved place uses the template's parkland ground.
    static func origin(of course: Course) -> Origin {
        if let place = CourseTrees.coordinate(of: course) {
            return Origin(latitude: place.latitude, longitude: place.longitude)
        }
        return Origin(latitude: 40, longitude: -83)
    }

    /// GeoJSON for one hole: the line from the mapped tee to the mapped pin, then the
    /// fairways, greens, bunkers, tees, water, woods and trees already on that hole.
    static func mapJSON(course: Course, hole: Hole) throws -> String {
        let origin = origin(of: course)
        var features: [[String: Any]] = []
        let tee = coordinate(hole.tee, origin: origin)
        let pin = coordinate(hole.pin, origin: origin)
        guard hypot(hole.pin.x - hole.tee.x, hole.pin.y - hole.tee.y) > 1 else {
            throw CourseError.holeNotFound("\(hole.number)")
        }
        features.append([
            "type": "Feature",
            "properties": [
                "golf": "hole",
                "ref": "\(hole.number)",
                "par": hole.par,
                "name": "\(course.name) · Hole \(hole.number)",
            ],
            "geometry": [
                "type": "LineString",
                "coordinates": [[tee.longitude, tee.latitude], [pin.longitude, pin.latitude]],
            ],
        ])

        for feature in hole.features {
            switch feature.kind {
            case .tree:
                guard let point = feature.polygon.first else { continue }
                let spot = coordinate(point, origin: origin)
                features.append([
                    "type": "Feature",
                    "properties": ["natural": "tree"],
                    "geometry": ["type": "Point", "coordinates": [spot.longitude, spot.latitude]],
                ])
            case .rough:
                continue
            default:
                guard feature.polygon.count >= 3, let tags = tags(for: feature.kind) else { continue }
                var ring = feature.polygon.map { point -> [Double] in
                    let spot = coordinate(point, origin: origin)
                    return [spot.longitude, spot.latitude]
                }
                if let first = ring.first, let last = ring.last, first != last {
                    ring.append(first)
                }
                features.append([
                    "type": "Feature",
                    "properties": tags,
                    "geometry": ["type": "Polygon", "coordinates": [ring]],
                ])
            }
        }

        let collection: [String: Any] = ["type": "FeatureCollection", "features": features]
        let data = try JSONSerialization.data(withJSONObject: collection)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CourseError.badResponse("The course map")
        }
        return text
    }

    /// Hole-yard point to longitude and latitude. +y in the hole frame is north.
    static func coordinate(_ point: CGPoint, origin: Origin) -> Origin {
        let east = Double(point.x) * CourseGeometry.metersPerYard
        let north = Double(point.y) * CourseGeometry.metersPerYard
        let lonScale = metersPerDegreeLon * cos(origin.latitude * .pi / 180)
        return Origin(
            latitude: origin.latitude + north / metersPerDegreeLat,
            longitude: lonScale == 0 ? origin.longitude : origin.longitude + east / lonScale
        )
    }

    private static func tags(for kind: Feature.Kind) -> [String: String]? {
        switch kind {
        case .fairway: return ["golf": "fairway"]
        case .green: return ["golf": "green"]
        case .bunker: return ["golf": "bunker"]
        case .tee: return ["golf": "tee"]
        case .water: return ["natural": "water"]
        case .woods: return ["natural": "wood"]
        case .rough, .tree: return nil
        }
    }
}
