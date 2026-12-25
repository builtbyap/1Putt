import Foundation

nonisolated struct OverpassResponse: Codable, Sendable {
    var elements: [OverpassElement]
}

nonisolated struct OverpassElement: Codable, Sendable {
    var type: String
    var id: Int64
    var tags: [String: String]?
    var geometry: [OverpassPoint]?
    var lat: Double?
    var lon: Double?
    var center: OverpassPoint?
    /// Relations only: the ways that make up the shape.
    var members: [OverpassMember]?

    /// The outlines of a shape made of several ways, such as a fairway with its bunkers cut
    /// out, as plain closed ways. Holes are left out: whatever is in them is mapped itself.
    var outlines: [OverpassElement] {
        guard type == "relation", let members else { return [] }
        var open = members.filter { $0.type == "way" && $0.role != "inner" }
            .compactMap(\.geometry).filter { $0.count >= 2 }
        var rings: [[OverpassPoint]] = []
        while var ring = open.popLast() {
            // A long outline is often split into pieces that share their end points.
            while ring.first != ring.last, let next = open.firstIndex(where: { $0.first == ring.last || $0.last == ring.last }) {
                let piece = open.remove(at: next)
                ring += (piece.first == ring.last ? piece : piece.reversed()).dropFirst()
            }
            if ring.first == ring.last, ring.count >= 4 { rings.append(ring) }
        }
        return rings.map { OverpassElement(type: "way", id: id, tags: tags, geometry: $0) }
    }
}

nonisolated struct OverpassMember: Codable, Sendable {
    var type: String
    var role: String?
    var geometry: [OverpassPoint]?
}

nonisolated struct OverpassPoint: Codable, Equatable, Sendable {
    var lat: Double
    var lon: Double
}

enum OverpassError: LocalizedError {
    case badResponse
    case httpStatus(Int)
    case empty

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "OpenStreetMap returned an unreadable response."
        case .httpStatus(let code):
            return "OpenStreetMap request failed (\(code))."
        case .empty:
            return "OpenStreetMap returned no course data."
        }
    }
}

enum OverpassClient {
    static let endpoint = URL(string: "https://overpass-api.de/api/interpreter")!

    static func nearbyCoursesQuery(latitude: Double, longitude: Double) -> String {
        let lat = coordinateText(latitude)
        let lon = coordinateText(longitude)
        return "[out:json][timeout:25];(way[\"leisure\"=\"golf_course\"](around:40000,\(lat),\(lon));relation[\"leisure\"=\"golf_course\"](around:40000,\(lat),\(lon)););out center tags;"
    }

    static func namedCoursesQuery(name: String, latitude: Double?, longitude: Double?) -> String {
        let escaped = escapeRegex(name)
        if let latitude, let longitude {
            let lat = coordinateText(latitude)
            let lon = coordinateText(longitude)
            return "[out:json][timeout:25];(way[\"leisure\"=\"golf_course\"][\"name\"~\"\(escaped)\",i](around:200000,\(lat),\(lon));relation[\"leisure\"=\"golf_course\"][\"name\"~\"\(escaped)\",i](around:200000,\(lat),\(lon)););out center tags;"
        }
        return "[out:json][timeout:25];(way[\"leisure\"=\"golf_course\"][\"name\"~\"\(escaped)\",i];relation[\"leisure\"=\"golf_course\"][\"name\"~\"\(escaped)\",i];);out center tags 40;"
    }

    static func courseFeaturesQuery(osmType: String, osmId: Int64) -> String {
        let selector = osmType == "relation" ? "relation(\(osmId))" : "way(\(osmId))"
        return "[out:json][timeout:60];\(selector);map_to_area->.c;(way[\"golf\"](area.c);node[\"golf\"=\"pin\"](area.c);node[\"natural\"=\"tree\"](area.c);way[\"natural\"=\"wood\"](area.c);way[\"landuse\"=\"forest\"](area.c);way[\"natural\"=\"water\"](area.c);relation[\"golf\"](area.c);relation[\"natural\"=\"water\"](area.c););out geom;"
    }

    static func fetch(query: String) async throws -> OverpassResponse {
        var lastError: Error = OverpassError.badResponse
        for attempt in 0..<3 {
            do {
                return try await fetchOnce(query: query)
            } catch {
                lastError = error
                guard attempt < 2, shouldRetry(error) else { throw error }
                try await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        throw lastError
    }

    private static func fetchOnce(query: String) async throws -> OverpassResponse {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("1Putt/1.0 (iOS; golf course import)", forHTTPHeaderField: "User-Agent")
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "data", value: query)]
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
        request.timeoutInterval = 70

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OverpassError.badResponse }
        guard (200...299).contains(http.statusCode) else { throw OverpassError.httpStatus(http.statusCode) }
        do {
            return try JSONDecoder().decode(OverpassResponse.self, from: data)
        } catch {
            throw OverpassError.badResponse
        }
    }

    private static func shouldRetry(_ error: Error) -> Bool {
        if let overpass = error as? OverpassError, case .httpStatus(let code) = overpass {
            return [429, 502, 503, 504].contains(code)
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain
    }

    private static func coordinateText(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    static func escapeRegex(_ text: String) -> String {
        let specials = CharacterSet(charactersIn: #"\.^$|?*+()[]{}"#)
        var escaped = ""
        for scalar in text.unicodeScalars {
            if specials.contains(scalar) || scalar == "\"" || scalar == "\\" {
                escaped.append("\\")
            }
            escaped.append(Character(scalar))
        }
        return escaped
    }
}
