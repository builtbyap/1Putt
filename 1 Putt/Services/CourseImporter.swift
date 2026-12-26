import CoreGraphics
import CoreLocation
import Foundation

enum CourseImportError: LocalizedError {
    case notMapped
    case missingGeometry

    var errorDescription: String? {
        switch self {
        case .notMapped:
            return "Course Unavailiable"
        case .missingGeometry:
            return "Course Unavailiable"
        }
    }
}

enum CourseImporter {
    static func summaries(
        from response: OverpassResponse,
        userLatitude: Double?,
        userLongitude: Double?
    ) -> [CourseSummary] {
        let userLocation: CLLocation? = {
            guard let userLatitude, let userLongitude else { return nil }
            return CLLocation(latitude: userLatitude, longitude: userLongitude)
        }()

        return response.elements.compactMap { element in
            guard element.type == "way" || element.type == "relation" else { return nil }
            let name = element.tags?["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return nil }
            guard let coordinate = coordinate(for: element) else { return nil }
            let distance: Double?
            if let userLocation {
                distance = userLocation.distance(
                    from: CLLocation(latitude: coordinate.lat, longitude: coordinate.lon)
                )
            } else {
                distance = nil
            }
            return CourseSummary(
                osmType: element.type,
                osmNumericId: element.id,
                name: name,
                latitude: coordinate.lat,
                longitude: coordinate.lon,
                distanceMeters: distance
            )
        }
        .sorted { lhs, rhs in
            switch (lhs.distanceMeters, rhs.distanceMeters) {
            case let (left?, right?):
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    static func loadCachedCourse(osmId: String) -> Course? {
        let url = cacheURL(osmId: osmId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Course.self, from: data)
    }

    /// Downloads a course again, for example to add trees to one saved before trees were imported.
    /// The saved copy is replaced only when the new download is playable.
    static func refresh(_ course: Course) async throws -> Course {
        let parts = course.osmId.split(separator: "/")
        guard parts.count == 2, let id = Int64(parts[1]) else { throw CourseImportError.notMapped }
        let summary = CourseSummary(
            osmType: String(parts[0]), osmNumericId: id, name: course.name,
            latitude: 0, longitude: 0, distanceMeters: nil
        )
        return try await importCourse(summary, useCache: false)
    }

    static func importCourse(_ summary: CourseSummary, useCache: Bool = true) async throws -> Course {
        // Tour courses ship with the app, so they open without a connection.
        let osmId = summary.osmId
        if let bundled = await Task.detached(operation: { TourCourses.course(osmId: osmId) }).value { return bundled }
        if useCache, let cached = loadCachedCourse(osmId: summary.osmId) {
            guard isMapped(cached) else { throw CourseImportError.notMapped }
            // Saved before the app read the canopy map: fetch it once more to add the trees.
            if cached.hasCanopyTrees == nil, let updated = try? await importCourse(summary, useCache: false) {
                return updated
            }
            // Saved before the course kept its place: fill it in from the search result.
            if cached.latitude == nil, summary.latitude != 0 || summary.longitude != 0 {
                var placed = cached
                placed.latitude = summary.latitude
                placed.longitude = summary.longitude
                try? save(placed)
                return placed
            }
            return cached
        }
        let query = OverpassClient.courseFeaturesQuery(osmType: summary.osmType, osmId: summary.osmNumericId)
        let response = try await OverpassClient.fetch(query: query)
        let elements = response.elements
        let mapped = elements.filter { $0.type == "way" && $0.tags?["golf"] != nil }.flatMap { latLons(from: $0) }
        // Trees are scenery: a course is still playable when the canopy map can't be reached.
        let canopy = try? await CanopyHeight.trees(around: mapped, margin: CourseGeometry.canopyYards * CourseGeometry.metersPerYard)
        let built: Course
        do {
            built = try await Task.detached(priority: .userInitiated) {
                try buildCourse(osmId: summary.osmId, name: summary.name, elements: elements, canopy: canopy)
            }.value
        } catch CourseImportError.missingGeometry {
            throw CourseImportError.notMapped
        }
        guard isMapped(built) else {
            throw CourseImportError.notMapped
        }
        try save(built)
        return built
    }

    /// The tour courses in the app follow the official scorecards, which a download would undo.
    static func canRefresh(_ course: Course) -> Bool {
        TourCourses.listing(osmId: course.osmId) == nil
    }

    static func isMapped(_ course: Course) -> Bool {
        CourseGeometry.isPlayable(
            holeNumbers: course.holes.map(\.number),
            holesHaveGreens: course.holes.map { hole in hole.features.contains { $0.kind == .green } }
        )
    }

    /// With a canopy map, trees come from there. Mapped woods are then left out, because the
    /// map already shows which parts of them have trees.
    nonisolated static func buildCourse(
        osmId: String, name: String, elements: [OverpassElement], canopy: [CanopyTree]? = nil
    ) throws -> Course {
        let elements = elements + elements.flatMap(\.outlines)
        let holeWays = elements.filter { $0.type == "way" && $0.tags?["golf"] == "hole" }
        let greens = polygons(in: elements, golf: "green")
        let fairways = polygons(in: elements, golf: "fairway")
        let bunkers = polygons(in: elements, golf: "bunker")
        // Ponds are often mapped as plain water, without a golf tag.
        let waters = elements.compactMap { element -> [CourseGeometry.LatLon]? in
            let golf = element.tags?["golf"]
            guard element.type == "way", golf == "water_hazard" || golf == "lateral_water_hazard"
                    || element.tags?["natural"] == "water" else { return nil }
            let points = latLons(from: element)
            return points.count >= 3 ? points : nil
        }
        let tees = polygons(in: elements, golf: "tee")
        let roughs = polygons(in: elements, golf: "rough")
        let woods = elements.compactMap { element -> [CourseGeometry.LatLon]? in
            guard element.type == "way",
                  element.tags?["natural"] == "wood" || element.tags?["landuse"] == "forest" else { return nil }
            let points = latLons(from: element)
            return points.count >= 3 ? points : nil
        }
        let trees = elements.compactMap { element -> CourseGeometry.LatLon? in
            guard element.type == "node", element.tags?["natural"] == "tree" else { return nil }
            return latLons(from: element).first
        }
        let pins = elements.compactMap { element -> CourseGeometry.LatLon? in
            guard element.type == "node", element.tags?["golf"] == "pin" else { return nil }
            guard let lat = element.lat, let lon = element.lon else { return nil }
            return CourseGeometry.LatLon(lat: lat, lon: lon)
        }

        var holes: [Hole] = []
        var latitude: Double?
        var longitude: Double?
        for way in holeWays {
            let line = CourseGeometry.teeFirst(latLons(from: way), greens: greens)
            guard line.count >= 2 else { continue }
            guard let ref = way.tags?["ref"], let number = Int(ref.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                continue
            }
            let par = Int(way.tags?["par"] ?? "") ?? 0
            let tee = line[0]
            if latitude == nil {
                latitude = tee.lat
                longitude = tee.lon
            }
            let greenEnd = line[line.count - 1]
            let green = CourseGeometry.greenOrStandIn(forHoleEnd: greenEnd, greens: greens)
            let pinLatLon = green.map { CourseGeometry.pin(in: $0, pins: pins) } ?? greenEnd

            var features: [Feature] = []
            if let green {
                features.append(Feature(kind: .green, polygon: project(green, tee: tee, greenEnd: greenEnd)))
            }
            features.append(contentsOf: assigned(fairways, kind: .fairway, holeLine: line, tee: tee, greenEnd: greenEnd))
            if par != 3, let strip = CourseGeometry.missingFairway(
                along: project(line, tee: tee, greenEnd: greenEnd),
                mapped: features.filter { $0.kind == .fairway }.map(\.polygon)
            ) {
                features.append(Feature(kind: .fairway, polygon: strip))
            }
            features.append(contentsOf: assigned(waters, kind: .water, holeLine: line, tee: tee, greenEnd: greenEnd))
            features.append(contentsOf: assigned(bunkers, kind: .bunker, holeLine: line, tee: tee, greenEnd: greenEnd))
            features.append(contentsOf: assigned(tees, kind: .tee, holeLine: line, tee: tee, greenEnd: greenEnd))
            features.append(contentsOf: assigned(roughs, kind: .rough, holeLine: line, tee: tee, greenEnd: greenEnd))
            for wood in woods where canopy == nil && CourseGeometry.woodsBorderHole(wood, holeLine: line, tee: tee) {
                features.append(Feature(kind: .woods, polygon: project(wood, tee: tee, greenEnd: greenEnd)))
            }
            let standing = canopyFeatures(canopy ?? [], holeLine: line, tee: tee, greenEnd: greenEnd, clearOf: features)
            for tree in trees where CourseGeometry.polygonBelongsToHole(
                [tree], holeLine: line, tee: tee, maxYards: CourseGeometry.treeYards
            ) {
                // Young trees are often mapped before they show up in the canopy.
                let spot = project([tree], tee: tee, greenEnd: greenEnd)
                let known = standing.contains { hypot($0.polygon[0].x - spot[0].x, $0.polygon[0].y - spot[0].y) < 6 }
                if !known { features.append(Feature(kind: .tree, polygon: spot)) }
            }
            features.append(contentsOf: standing)

            holes.append(
                Hole(
                    number: number,
                    par: par,
                    tee: CourseGeometry.toHoleYards(tee, tee: tee, greenEnd: greenEnd),
                    pin: CourseGeometry.toHoleYards(pinLatLon, tee: tee, greenEnd: greenEnd),
                    features: features
                )
            )
        }

        holes.sort { $0.number < $1.number }
        guard !holes.isEmpty else { throw CourseImportError.missingGeometry }
        return Course(
            osmId: osmId, name: name, holes: holes, hasCanopyTrees: canopy != nil,
            latitude: latitude, longitude: longitude
        )
    }

    /// Canopy trees near a hole, nearest first, leaving out crowns that hang over the mown
    /// areas and hazards in `playing`, or stand in the line of play. The canopy map is a few
    /// years old, so it can still show trees that were cut down.
    private nonisolated static func canopyFeatures(
        _ canopy: [CanopyTree],
        holeLine: [CourseGeometry.LatLon],
        tee: CourseGeometry.LatLon,
        greenEnd: CourseGeometry.LatLon,
        clearOf playing: [Feature]
    ) -> [Feature] {
        guard !canopy.isEmpty else { return [] }
        let line = project(holeLine, tee: tee, greenEnd: greenEnd)
        let clearance = 3.0
        let areas = playing.filter { $0.kind != .rough && $0.kind != .woods && $0.kind != .tree }.map { feature in
            let xs = feature.polygon.map(\.x), ys = feature.polygon.map(\.y)
            let box = CGRect(
                x: xs.min() ?? 0, y: ys.min() ?? 0,
                width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0)
            )
            return (box: box.insetBy(dx: -clearance, dy: -clearance), polygon: feature.polygon)
        }
        return canopy.compactMap { tree -> (distance: Double, feature: Feature)? in
            let spot = CourseGeometry.toHoleYards(tree.location, tee: tee, greenEnd: greenEnd)
            let distance = CourseGeometry.distance(spot, toPolyline: line)
            guard distance <= CourseGeometry.canopyYards, distance >= CourseGeometry.clearLineYards,
                  !areas.contains(where: {
                      $0.box.contains(spot) && CourseGeometry.distance(spot, toPolygon: $0.polygon) < clearance
                  }) else { return nil }
            return (distance, Feature(kind: .tree, polygon: [spot], heightMeters: tree.heightMeters))
        }
        .sorted { $0.distance < $1.distance }
        .prefix(TreeScatter.maxTrees)
        .map(\.feature)
    }

    private nonisolated static func assigned(
        _ polygons: [[CourseGeometry.LatLon]],
        kind: Feature.Kind,
        holeLine: [CourseGeometry.LatLon],
        tee: CourseGeometry.LatLon,
        greenEnd: CourseGeometry.LatLon
    ) -> [Feature] {
        polygons.compactMap { polygon in
            guard CourseGeometry.polygonBelongsToHole(polygon, holeLine: holeLine, tee: tee) else { return nil }
            return Feature(kind: kind, polygon: project(polygon, tee: tee, greenEnd: greenEnd))
        }
    }

    private nonisolated static func project(
        _ polygon: [CourseGeometry.LatLon],
        tee: CourseGeometry.LatLon,
        greenEnd: CourseGeometry.LatLon
    ) -> [CGPoint] {
        polygon.map { CourseGeometry.toHoleYards($0, tee: tee, greenEnd: greenEnd) }
    }

    private nonisolated static func polygons(in elements: [OverpassElement], golf: String) -> [[CourseGeometry.LatLon]] {
        elements.compactMap { element in
            guard element.type == "way", element.tags?["golf"] == golf else { return nil }
            let points = latLons(from: element)
            return points.count >= 3 ? points : nil
        }
    }

    private nonisolated static func latLons(from element: OverpassElement) -> [CourseGeometry.LatLon] {
        if let geometry = element.geometry, !geometry.isEmpty {
            return geometry.map { CourseGeometry.LatLon(lat: $0.lat, lon: $0.lon) }
        }
        if let lat = element.lat, let lon = element.lon {
            return [CourseGeometry.LatLon(lat: lat, lon: lon)]
        }
        return []
    }

    private static func coordinate(for element: OverpassElement) -> CourseGeometry.LatLon? {
        if let center = element.center {
            return CourseGeometry.LatLon(lat: center.lat, lon: center.lon)
        }
        if let lat = element.lat, let lon = element.lon {
            return CourseGeometry.LatLon(lat: lat, lon: lon)
        }
        if let first = element.geometry?.first {
            return CourseGeometry.LatLon(lat: first.lat, lon: first.lon)
        }
        return nil
    }

    private static func cacheURL(osmId: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("Courses", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileName = osmId.replacingOccurrences(of: "/", with: "-") + ".json"
        return directory.appendingPathComponent(fileName)
    }

    private static func save(_ course: Course) throws {
        let data = try JSONEncoder().encode(course)
        try data.write(to: cacheURL(osmId: course.osmId), options: .atomic)
    }
}
