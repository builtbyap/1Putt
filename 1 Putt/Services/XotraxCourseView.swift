import Combine
import SwiftUI
import WebKit

// Turns OpenStreetMap golf holes into the 3D course view.
// Setup: add course.html and this file to the app target. Requires iOS 15 or later.
//
//   @StateObject private var course = CourseController()
//   XotraxCourseView(controller: course)
//       .task { await course.openHole(ref: "1", south: 33.50, west: -84.11, north: 33.52, east: -84.09) }
//
// Already have the Overpass or GeoJSON text? Call openHole(ref:mapJSON:) instead.
// The look (parkland, links, desert, tropical) is picked from the location and map.
// To choose it yourself, add style: .links, .desert, .tropical or .parkland.

// MARK: - Shot

struct LaunchShot {
    var ballSpeed: Double      // mph
    var launch: Double         // degrees
    var direction: Double = 0  // degrees, right is positive
    var spin: Double           // rpm
    var axis: Double = 0       // spin axis tilt in degrees, right is positive
    var clubSpeed: Double? = nil   // mph, fills in club speed and smash factor
    var carry: Double? = nil       // yards, from the Jetson. Driving range only
    var total: Double? = nil       // yards, from the Jetson. Driving range only
}

struct ShotResult {
    var carry: Double          // yards
    var total: Double          // yards
    var toPin: Double          // yards
    var lie: String            // Fairway, Rough, Bunker, Green, Water...
    var holed = false
    var simulatedPutts: Int?   // from the circles: 1, 2 or 3
    var score: Int?            // set when the hole is finished
    var toPar: Int?            // nil when the map has no par
}

/// One scored shot on the target range. All distances are in yards.
struct RangeShot: Identifiable {
    let id = UUID()
    var number: Int            // matches the shot in the on-screen list
    var tee: String, target: String
    var targetYards: Double, carry: Double, total: Double
    var side: Double           // right of the flag is positive
    var long: Double           // past the flag is positive
    var toPin: Double
    var points: Int            // 100 at the flag, 0 once the miss reaches 15% of the distance
    var lie: String

    init(_ body: [String: Any]) {
        func value(_ key: String) -> Double { (body[key] as? NSNumber)?.doubleValue ?? 0 }
        self.number = (body["number"] as? NSNumber)?.intValue ?? 0
        tee = body["tee"] as? String ?? ""
        target = body["target"] as? String ?? ""
        lie = body["lie"] as? String ?? ""
        targetYards = value("targetYards"); carry = value("carry"); total = value("total")
        side = value("side"); long = value("long"); toPin = value("toPin")
        points = Int(value("points"))
    }
}

/// Ground and distance information for the next shot.
struct ShotSlope {
    var yards = 0.0            // straight-line distance to the pin
    var playsLike = 0.0        // the flat-ground distance that matches this shot
    var elevationFeet = 0.0    // pin above the ball is positive
    var lieUphill = 0.0        // degrees, downhill is negative
    var lieRight = 0.0         // degrees the ground falls to the right, left is negative
}

/// What the green-reading view shows. The putt values are nil until the ball is on the green.
struct GreenRead {
    var feet: Double?          // length of the putt
    var playsFeet: Double?     // the flat putt that needs the same speed
    var aimInches: Double?     // aim this far right of the hole, left is negative
    var riseInches: Double?    // uphill is positive
    var ballSpeed: Double?     // mph for the suggested line
    var slopePercent: Double?  // whole green, before the ball is on it
    var falls: String?         // for example "front left"
}

/// Where the flag sits on every green.
enum PinPosition: Int, CaseIterable, Identifiable {
    case hardest = 1, hard, medium, easiest
    var id: Int { rawValue }
    var title: String { "Pin \(rawValue)" }
    var detail: String { ["Hardest", "Hard", "Medium", "Easiest"][rawValue - 1] }
}

/// One shot on the driving range. Distances are in yards.
struct DrivingShot: Identifiable {
    let id = UUID()
    var number: Int            // matches the shot in the on-screen list
    var ballSpeed: Double, launch: Double, spin: Double
    var carry: Double, total: Double
    var side: Double           // where it stopped, right of center is positive
    var peakFeet: Double
    var lie: String
    var club: String

    init(_ body: [String: Any]) {
        func number(_ key: String) -> Double { (body[key] as? NSNumber)?.doubleValue ?? 0 }
        self.number = (body["number"] as? NSNumber)?.intValue ?? 0
        ballSpeed = number("ballSpeed"); launch = number("launch"); spin = number("spin")
        carry = number("carry"); total = number("total"); side = number("side")
        peakFeet = number("peakFeet")
        lie = body["lie"] as? String ?? ""
        club = body["club"] as? String ?? ""
    }
}

enum CourseStyle: String, CaseIterable {
    case automatic = "auto", parkland, links, desert, tropical
}

enum CourseError: LocalizedError {
    case badResponse(String), holeNotFound(String)
    var errorDescription: String? {
        switch self {
        case .badResponse(let source): return "\(source) did not return usable data. Try again in a minute."
        case .holeNotFound(let ref): return "Hole \(ref) has no golf=hole line in this map data."
        }
    }
}

// MARK: - Map and elevation downloads

enum CourseData {
    static func form(_ fields: [String: String], to url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Xotrax/1.0", forHTTPHeaderField: "User-Agent")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CourseError.badResponse(url.host ?? "The server")
        }
        return data
    }

    /// Every golf feature, pond, wood and tree in a bounding box. Save the result: one download covers all 18 holes.
    static func overpass(south: Double, west: Double, north: Double, east: Double) async throws -> String {
        let query = """
        [out:json][timeout:50][bbox:\(south),\(west),\(north),\(east)];
        (nwr["golf"];wr["natural"="water"];wr["natural"="wood"];wr["landuse"="forest"];node["natural"="tree"];
         wr["natural"="scrub"];wr["natural"="heath"];
         way["natural"="coastline"](\(south - 0.015),\(west - 0.025),\(north + 0.015),\(east + 0.025)););
        out geom;
        """
        let data = try await form(["data": query], to: URL(string: "https://overpass-api.de/api/interpreter")!)
        guard let text = String(data: data, encoding: .utf8) else { throw CourseError.badResponse("OpenStreetMap") }
        return text
    }

    /// Longitude and latitude points of the hole line, tee to green.
    static func holeLine(ref: String, mapJSON: String) throws -> [(lon: Double, lat: Double)] {
        let root = try JSONSerialization.jsonObject(with: Data(mapJSON.utf8)) as? [String: Any] ?? [:]
        func matches(_ tags: [String: Any]) -> Bool {
            guard tags["golf"] as? String == "hole", let value = tags["ref"] else { return false }
            return "\(value)" == ref
        }
        for way in root["elements"] as? [[String: Any]] ?? [] where matches(way["tags"] as? [String: Any] ?? [:]) {
            let line = (way["geometry"] as? [[String: Any]] ?? []).compactMap { point -> (lon: Double, lat: Double)? in
                guard let lon = point["lon"] as? Double, let lat = point["lat"] as? Double else { return nil }
                return (lon: lon, lat: lat)
            }
            if line.count > 1 { return line }
        }
        for feature in root["features"] as? [[String: Any]] ?? [] {
            let properties = feature["properties"] as? [String: Any] ?? [:]
            guard matches(properties["tags"] as? [String: Any] ?? properties),
                  let geometry = feature["geometry"] as? [String: Any],
                  let coordinates = geometry["coordinates"] as? [[Double]], coordinates.count > 1 else { continue }
            return coordinates.map { (lon: $0[0], lat: $0[1]) }
        }
        throw CourseError.holeNotFound(ref)
    }

    /// Real ground heights around the hole from USGS 3DEP (United States only), as a grid with north first.
    static func elevation(around line: [(lon: Double, lat: Double)]) async throws -> [String: Any] {
        let midLat = line.map(\.lat).reduce(0, +) / Double(line.count)
        let metersPerLat = 110_574.0, metersPerLon = 111_320 * cos(midLat * .pi / 180), margin = 130.0
        let west = line.map(\.lon).min()! - margin / metersPerLon, east = line.map(\.lon).max()! + margin / metersPerLon
        let south = line.map(\.lat).min()! - margin / metersPerLat, north = line.map(\.lat).max()! + margin / metersPerLat
        let width = (east - west) * metersPerLon, height = (north - south) * metersPerLat
        let spacing = max(6, (width * height / 4000).squareRoot())
        let cols = Int((width / spacing).rounded(.up)) + 1, rows = Int((height / spacing).rounded(.up)) + 1

        var points: [[Double]] = []
        for row in 0..<rows {
            for col in 0..<cols {
                points.append([west + (east - west) * Double(col) / Double(cols - 1),
                               north - (north - south) * Double(row) / Double(rows - 1)])
            }
        }
        var heights = [Double?](repeating: nil, count: points.count)
        let url = URL(string: "https://elevation.nationalmap.gov/arcgis/rest/services/3DEPElevation/ImageServer/getSamples")!
        let batch = 500
        for start in stride(from: 0, to: points.count, by: batch) {
            let part = Array(points[start..<min(start + batch, points.count)])
            let geometry = try JSONSerialization.data(withJSONObject: ["points": part, "spatialReference": ["wkid": 4326]])
            let data = try await form(["geometry": String(decoding: geometry, as: UTF8.self),
                                       "geometryType": "esriGeometryMultipoint", "returnFirstValueOnly": "true",
                                       "interpolation": "RSP_BilinearInterpolation", "f": "json"], to: url)
            let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let samples = reply?["samples"] as? [[String: Any]] else { throw CourseError.badResponse("USGS elevation") }
            for sample in samples {
                guard let id = sample["locationId"] as? Int, part.indices.contains(id),
                      let raw = sample["value"], let value = Double("\(raw)"), value > -500, value < 9000 else { continue }
                heights[start + id] = value
            }
        }
        let known = heights.compactMap { $0 }
        // Seaside holes have no heights over the ocean, so a partly filled grid is fine.
        guard known.count > points.count / 3 else { throw CourseError.badResponse("USGS elevation") }
        let average = known.reduce(0, +) / Double(known.count)
        var last = average
        let values = heights.map { value -> Double in last = value ?? last; return last }   // fill rare gaps
        return ["west": west, "south": south, "east": east, "north": north, "cols": cols, "rows": rows, "values": values]
    }
}

// MARK: - 3D view

@MainActor
final class CourseController: NSObject, ObservableObject {
    @Published var isLoading = false
    @Published var lastShot: ShotResult?
    @Published var rangeTees: [String] = []      // filled in once the range opens
    @Published var rangeTargets: [String] = []
    @Published var rangeTarget: (name: String, yards: Double)?
    @Published var rangeShots: [RangeShot] = []
    @Published var drivingShots: [DrivingShot] = []
    @Published var rangeClub = "Driver"
    @Published var rangeFocus = false
    @Published var challengeTotal: Int?          // out of 1000, set when ten shots are done
    @Published private(set) var pin: PinPosition = .easiest   // change it with setPin(_:)
    @Published private(set) var slope = ShotSlope()
    @Published private(set) var isSlopeOn = true   // change it with setSlope(_:)
    @Published private(set) var greenRead: GreenRead?
    @Published private(set) var circlesOn = true   // change it with setPuttingCircles(_:)
    @Published var style: CourseStyle?       // the look in use
    @Published var message: String?          // show this to the player
    @Published var holeFinished = false      // the ball is in, or the circles ended the hole
    @Published var holeName = ""
    let webView: WKWebView
    private var engineReady = false
    private var waiting: [() -> Void] = []
    private var savedMap: (key: String, json: String)?

    /// Courses use course.html. The driving range and target range use range.html.
    init(page: String = "course") {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(
            WKUserScript(source: "window.XOTRAX_APP = true", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(MessageRelay(self), name: "xotrax")
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if let url = Bundle.main.url(forResource: page, withExtension: "html")
            ?? Bundle.main.url(forResource: page, withExtension: "html", subdirectory: "Web") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            message = "\(page).html is missing from the app target."
        }
    }

    /// Downloads the map for the bounding box once, then builds the hole.
    func openHole(ref: String, south: Double, west: Double, north: Double, east: Double,
                  style: CourseStyle = .automatic) async {
        let key = "\(south),\(west),\(north),\(east)"
        if savedMap?.key != key {
            isLoading = true
            do { savedMap = (key, try await CourseData.overpass(south: south, west: west, north: north, east: east)) }
            catch { isLoading = false; message = error.localizedDescription; return }
        }
        if let json = savedMap?.json { await openHole(ref: ref, mapJSON: json, style: style) }
    }

    /// Builds a hole from map data you already have.
    func openHole(ref: String, mapJSON: String, style: CourseStyle = .automatic) async {
        isLoading = true
        message = nil
        holeFinished = false
        var options: [String: Any] = ["ref": ref, "style": style.rawValue]
        do {
            let line = try CourseData.holeLine(ref: ref, mapJSON: mapJSON)
            do { options["elevation"] = try await CourseData.elevation(around: line) }
            catch { message = "Real elevation isn't available here, so the slopes are estimated." }
        } catch { isLoading = false; message = error.localizedDescription; return }
        call("await xotrax.loadHole(map, options)", ["map": mapJSON, "options": options])
    }

    /// Opens a hole the app already mapped. The template draws that hole's ground,
    /// and the look matches the course's own terrain and surroundings.
    /// Tour courses open from the copy in the app, with no download.
    func openMappedHole(course: Course, hole: Hole) async {
        isLoading = true
        message = nil
        holeFinished = false
        lastShot = nil
        let style = CourseEnvironment.style(for: course)
        do {
            let mapJSON = try CourseMapExport.mapJSON(course: course, hole: hole)
            var options: [String: Any] = ["ref": "\(hole.number)", "style": style.rawValue]
            // Real heights when the elevation service answers quickly. The hole still opens
            // on the template terrain for this environment when it does not.
            if let line = try? CourseData.holeLine(ref: "\(hole.number)", mapJSON: mapJSON),
               let elevation = await elevationSoon(around: line) {
                options["elevation"] = elevation
            }
            call("await xotrax.loadHole(map, options)", ["map": mapJSON, "options": options])
        } catch {
            isLoading = false
            message = error.localizedDescription
        }
    }

    /// USGS heights, given a few seconds. A slow or missing answer leaves the template terrain.
    private func elevationSoon(around line: [(lon: Double, lat: Double)]) async -> [String: Any]? {
        let fetch = Task { try? await CourseData.elevation(around: line) }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(6))
            fetch.cancel()
        }
        let heights = await fetch.value
        timeout.cancel()
        return heights
    }

    func play(_ shot: LaunchShot, club: String = "Shot") {
        var values: [String: Any] = [
            "ballSpeed": shot.ballSpeed, "launch": shot.launch, "direction": shot.direction,
            "spin": shot.spin, "axis": shot.axis]
        if let clubSpeed = shot.clubSpeed, clubSpeed > 0 { values["clubSpeed"] = clubSpeed }
        if let carry = shot.carry, carry > 0 { values["carry"] = carry }
        if let total = shot.total, total > 0 { values["total"] = total }
        call("xotrax.playShot(shot, club)", ["club": club, "shot": values])
    }

    /// Moves the flag on the current hole, or on every range green, and keeps the choice for the next hole.
    /// Ignored while a ball is moving or during the 10-shot challenge.
    func setPin(_ position: PinPosition) {
        call("xotrax.setPin(pin)", ["pin": position.rawValue])
    }

    /// On: uneven lies change the shot and plays-like yardage shows.
    /// Off: the monitor's numbers are used exactly. The ball still lands and rolls on the real terrain.
    func setSlope(_ on: Bool) { call("xotrax.setSlope(on)", ["on": on]) }

    /// Shows slope colors, downhill arrows and, once the ball is on the green, the suggested line.
    /// Send putts with play(_:) like any other shot; launch under 7 degrees on the green rolls.
    func readGreen(_ on: Bool) {
        if !on { greenRead = nil }
        call("xotrax.readGreen(on)", ["on": on])
    }

    /// On: inside the inner circle is 1 putt, the outer circle 2, anywhere else on the green 3.
    /// Off: the player putts out. Sizes are the distance from the pin in feet.
    func setPuttingCircles(_ on: Bool, innerFeet: Double = 8, outerFeet: Double = 25) {
        call("xotrax.setCircles(on, sizes)", ["on": on, "sizes": ["inner": innerFeet, "outer": outerFeet]])
    }

    /// Opens a built-in hole: .parkland (Heron Bend), .links (Marram Point),
    /// .desert (Copper Wash) or .tropical (Lantana Cove). Works offline.
    func openSample(_ style: CourseStyle) {
        isLoading = true
        message = nil
        holeFinished = false
        let name = style == .automatic ? CourseStyle.parkland : style
        call("await xotrax.openSample(name)", ["name": name.rawValue])
    }

    // MARK: Driving range

    /// Call this if the Jetson sends its carry and total (yards) after the ball data.
    /// They show right away and update the latest driving range shot. Ignored on the target range and courses,
    /// where carry shows when the ball lands and total when it stops.
    func setDistances(carry: Double, total: Double) {
        call("xotrax.setDistances(carry, total)", ["carry": carry, "total": total])
    }

    /// Opens Cinder Oak Range: a wide fairway with distance lines and no targets.
    /// A shot with direction 0 goes straight down the middle.
    func openDrivingRange() {
        isLoading = true
        message = nil
        holeFinished = false
        drivingShots = []
        rangeClub = "Driver"
        call("await xotrax.openDrivingRange()", [:])
    }

    /// Picks a club from the range list, starting at Driver.
    func setClub(_ index: Int) {
        call("xotrax.setClub(index)", ["index": index])
    }

    /// Approximate carry for a simulated range shot with the selected club.
    var rangeClubYards: Double {
        switch rangeClub {
        case "Driver": return 250
        case "3 wood": return 230
        case "Hybrid": return 210
        case "4 iron": return 195
        case "5 iron": return 185
        case "6 iron": return 175
        case "7 iron": return 165
        case "8 iron": return 150
        case "9 iron": return 140
        case "Pitching wedge": return 120
        case "Gap wedge": return 105
        case "Sand wedge": return 90
        case "Lob wedge": return 75
        default: return 150
        }
    }

    // MARK: Target range

    /// Opens Pinehollow Range. Then call play(_:) for each shot from the monitor.
    /// A shot with direction 0 goes straight at the selected target.
    func openRange() {
        isLoading = true
        message = nil
        holeFinished = false
        rangeShots = []
        challengeTotal = nil
        rangeFocus = false
        call("await xotrax.openRange()", [:])
    }

    /// Names come from rangeTees and rangeTargets, for example aim(tee: "High tee", target: "Green 14").
    func aim(tee: String? = nil, target: String? = nil) {
        var options: [String: Any] = [:]
        if let tee { options["tee"] = tee }
        if let target {
            options["target"] = target
            rangeFocus = true
        }
        call("xotrax.setRange(options)", ["options": options])
    }

    /// Aiming at a target hides the other flags and fades the other greens.
    /// Pass false to show every green again, true to focus on the current target.
    func focusOnTarget(_ on: Bool) {
        rangeFocus = on
        call("xotrax.setFocus(on)", ["on": on])
    }

    func startChallenge() { rangeShots = []; challengeTotal = nil; call("xotrax.startChallenge()", [:]) }
    func stopChallenge() { rangeShots = []; call("xotrax.stopChallenge()", [:]) }
    func clearRange() { rangeShots = []; drivingShots = []; call("xotrax.clearRange()", [:]) }

    /// Tee, Ball, Approach, Bunker, Green or Flyover.
    func show(_ view: String) { call("xotrax.setView(name)", ["name": view]) }
    func restartHole() {
        holeFinished = false
        lastShot = nil
        call("xotrax.teeUp()", [:])
    }

    private func call(_ script: String, _ arguments: [String: Any]) {
        let work = { [weak self] in
            guard let self else { return }
            self.webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
                if case .failure(let error) = result {
                    self?.isLoading = false
                    if self?.message == nil { self?.message = error.localizedDescription }
                }
            }
        }
        if engineReady { work() } else { waiting.append(work) }
    }

    fileprivate func receive(_ body: [String: Any]) {
        switch body["type"] as? String {
        case "engineReady":
            engineReady = true
            let queued = waiting
            waiting = []
            queued.forEach { $0() }
        case "ready":
            isLoading = false
            holeName = body["name"] as? String ?? holeName
            style = (body["style"] as? String).flatMap(CourseStyle.init(rawValue:))
            let range = body["range"] as? [String: Any]
            rangeTees = range?["tees"] as? [String] ?? []
            rangeTargets = range?["targets"] as? [String] ?? []
            if let value = body["pin"] as? Int, let position = PinPosition(rawValue: value) { pin = position }
        case "pin":
            if let value = body["pin"] as? Int, let position = PinPosition(rawValue: value) { pin = position }
        case "holeEnded":
            // Circles were switched on while the ball was already on the green.
            lastShot?.simulatedPutts = (body["simulatedPutts"] as? NSNumber)?.intValue
            lastShot?.score = (body["score"] as? NSNumber)?.intValue
            lastShot?.toPar = (body["toPar"] as? NSNumber)?.intValue
            holeFinished = true
        case "circles":
            circlesOn = body["on"] as? Bool ?? true
        case "greenRead":
            func value(_ key: String) -> Double? { (body[key] as? NSNumber)?.doubleValue }
            greenRead = GreenRead(feet: value("feet"), playsFeet: value("playsFeet"), aimInches: value("aimInches"),
                                  riseInches: value("riseInches"), ballSpeed: value("speed"),
                                  slopePercent: value("slopePercent"), falls: body["falls"] as? String)
        case "slope":
            func number(_ key: String) -> Double { (body[key] as? NSNumber)?.doubleValue ?? 0 }
            isSlopeOn = body["on"] as? Bool ?? true
            slope = ShotSlope(yards: number("yards"), playsLike: number("playsLike"),
                              elevationFeet: number("elevationFeet"),
                              lieUphill: number("lieUphill"), lieRight: number("lieRight"))
        case "rangeAim":
            rangeTarget = (body["target"] as? String ?? "", body["yards"] as? Double ?? 0)
        case "club":
            rangeClub = body["club"] as? String ?? rangeClub
        case "focus":
            rangeFocus = body["on"] as? Bool ?? rangeFocus
        case "drivingShotDeleted":
            if let number = (body["number"] as? NSNumber)?.intValue { drivingShots.removeAll { $0.number == number } }
        case "drivingShotUpdated":
            if let number = (body["number"] as? NSNumber)?.intValue,
               let index = drivingShots.firstIndex(where: { $0.number == number }) {
                drivingShots[index].carry = (body["carry"] as? NSNumber)?.doubleValue ?? drivingShots[index].carry
                drivingShots[index].total = (body["total"] as? NSNumber)?.doubleValue ?? drivingShots[index].total
                drivingShots[index].side = (body["side"] as? NSNumber)?.doubleValue ?? drivingShots[index].side
                drivingShots[index].lie = body["lie"] as? String ?? drivingShots[index].lie
            }
        case "drivingShot":
            drivingShots.append(DrivingShot(body))
        case "rangeShotDeleted":
            if let number = (body["number"] as? NSNumber)?.intValue { rangeShots.removeAll { $0.number == number } }
        case "rangeShot":
            rangeShots.append(RangeShot(body))
        case "challengeEnded":
            challengeTotal = (body["total"] as? NSNumber)?.intValue
        case "shotEnded":
            lastShot = ShotResult(carry: body["carry"] as? Double ?? 0, total: body["total"] as? Double ?? 0,
                                  toPin: body["toPin"] as? Double ?? 0, lie: body["lie"] as? String ?? "",
                                  holed: body["holed"] as? Bool ?? false,
                                  simulatedPutts: (body["simulatedPutts"] as? NSNumber)?.intValue,
                                  score: (body["score"] as? NSNumber)?.intValue,
                                  toPar: (body["toPar"] as? NSNumber)?.intValue)
            if lastShot?.holed == true || lastShot?.score != nil { holeFinished = true }
        case "error":
            isLoading = false
            message = body["message"] as? String
        default: break
        }
    }
}

/// Weak link, so the web view does not keep the controller alive.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var owner: CourseController?
    init(_ owner: CourseController) { self.owner = owner }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        owner?.receive(body)
    }
}

struct XotraxCourseView: UIViewRepresentable {
    @ObservedObject var controller: CourseController
    func makeUIView(context: Context) -> WKWebView { controller.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
