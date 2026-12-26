import Combine
import Foundation
import Network
import SwiftUI
import UIKit

/// Listens for shots and alignment camera frames from the launch monitor that advertises
/// `_golfshot._tcp` over Bonjour. The only message sent back is the chipping-mode command.
final class LaunchMonitorLink: ObservableObject {
    struct Shot: Identifiable {
        let shot: Int
        let time: String
        let ball_mph: Double?
        let club_mph: Double?
        let launch_deg: Double?
        /// Positive is right of target, negative is left.
        let direction_deg: Double?
        let carry_yds: Double?
        let total_yds: Double?
        /// Positive is right of target, negative is left.
        let curve_yds: Double?
        let apex_yds: Double?
        let spin_rpm: Double?
        /// Positive curves the ball right.
        let spin_axis_deg: Double?
        let attack_deg: Double?
        let club_path_deg: Double?
        let face_to_path_deg: Double?
        let smash: Double?
        /// True when the monitor measured this shot in chip mode. Missing means false.
        let chip: Bool?

        var isChip: Bool { chip ?? false }

        /// The same numbers, copied into `ShotData` for the range and dashboard. Nothing is calculated.
        fileprivate(set) var flightShotData: ShotData?

        var id: String { "\(time)-\(shot)" }

        /// Reads a shot from the monitor's JSON. Accepts the documented names and the
        /// names used by the Jetson shot server (`ball_speed`, `carry`, and so on).
        /// Numbers may arrive as JSON numbers or numeric strings. `shot` and `time` are optional.
        init?(json: [String: Any], fallbackShot: Int) {
            let body = Self.flattened(json)
            shot = Self.int(body, ["shot", "shot_number", "id"]) ?? fallbackShot
            time = Self.string(body, ["time", "timestamp"]) ?? ISO8601DateFormatter().string(from: Date())
            ball_mph = Self.number(body, ["ball_mph", "ball_speed", "ballSpeed", "ballSpeedMph"])
            club_mph = Self.number(body, ["club_mph", "club_speed", "clubSpeed", "clubSpeedMph"])
            // The monitor sends launch_deg when it measured launch, and flight_launch_deg
            // for the launch it used for the flight when launch wasn't measured.
            launch_deg = Self.number(body, ["launch_deg", "launch_angle", "launchAngle", "launchAngleDeg", "flight_launch_deg"])
            direction_deg = Self.number(body, ["direction_deg", "launch_direction", "direction", "azimuth", "azimuthDeg"])
            carry_yds = Self.number(body, ["carry_yd", "carry_yds", "carry", "carry_yards", "carryYards"])
            total_yds = Self.number(body, ["total_yd", "total_yds", "total", "total_yards", "totalYards"])
            curve_yds = Self.number(body, ["side_yd", "curve_yds", "curve", "curve_yards", "offline_yds", "offline", "side"])
            if let yards = Self.number(body, ["apex_yd", "apex_yds", "apex_yards", "apexYards"]) {
                apex_yds = yards
            } else if let feet = Self.number(body, ["apex_ft"]) {
                apex_yds = feet / 3
            } else {
                apex_yds = Self.number(body, ["apex"])
            }
            spin_rpm = Self.number(body, ["spin_rpm", "spin_rate", "spin", "spinRate", "spinRateRpm"])
            spin_axis_deg = Self.number(body, ["spin_axis_deg", "spin_axis", "spinAxis", "spinAxisDeg"])
            attack_deg = Self.number(body, ["attack_deg", "attack", "attack_angle", "attackAngle"])
            club_path_deg = Self.number(body, ["club_path_deg", "club_path", "path", "clubPath"])
            face_to_path_deg = Self.number(body, ["face_to_path_deg", "face_to_path", "faceToPath"])
            smash = Self.number(body, ["smash", "smash_factor", "smashFactor"])
            if let flag = body["chip"] as? Bool {
                chip = flag
            } else if let number = body["chip"] as? NSNumber {
                chip = number.boolValue
            } else {
                chip = nil
            }

            let hasMetric = [ball_mph, club_mph, launch_deg, carry_yds, total_yds, spin_rpm].contains { $0 != nil }
            guard hasMetric else { return nil }
        }

        private static func flattened(_ json: [String: Any]) -> [String: Any] {
            var body = json
            for key in ["metrics", "data", "result"] {
                if let nested = json[key] as? [String: Any] {
                    for (nestedKey, value) in nested where body[nestedKey] == nil {
                        body[nestedKey] = value
                    }
                }
            }
            if let nested = json["shot"] as? [String: Any] {
                for (nestedKey, value) in nested where body[nestedKey] == nil {
                    body[nestedKey] = value
                }
            }
            return body
        }

        private static func number(_ json: [String: Any], _ keys: [String]) -> Double? {
            for key in keys {
                guard let value = json[key], !(value is NSNull) else { continue }
                if let number = value as? NSNumber { return number.doubleValue }
                if let text = value as? String, let number = Double(text) { return number }
            }
            return nil
        }

        private static func int(_ json: [String: Any], _ keys: [String]) -> Int? {
            number(json, keys).map { Int($0.rounded()) }
        }

        private static func string(_ json: [String: Any], _ keys: [String]) -> String? {
            for key in keys {
                if let text = json[key] as? String, !text.isEmpty { return text }
            }
            return nil
        }
    }

    /// Each newly hit shot, once. Shots replayed on connect and corrections to the shot
    /// that was just sent only update `shots`, so a round never counts them as strokes.
    let liveShots = PassthroughSubject<Shot, Never>()
    /// Carry and total that arrive after the ball data for the shot just played.
    /// The driving range uses these to match the flight. Courses keep the simulated distances.
    let distanceUpdates = PassthroughSubject<(carry: Double, total: Double), Never>()
    private var lastAcceptedAt = Date.distantPast

    @Published var connected = false
    @Published var shots: [Shot] = []
    @Published var cameraImage: UIImage?
    /// IP address of the connected launch monitor, used for the alignment camera page.
    @Published var monitorHost: String?
    /// Current chipping mode reported by the monitor. The toggle writes this through `setChipMode`.
    @Published private(set) var chipMode = false

    private static let serviceType = "_golfshot._tcp"

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var restartPending = false

    func start() {
        guard browser == nil else { return }

        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.connection == nil, let first = results.first else { return }
                self.connect(to: first.endpoint)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .failed = state {
                    self?.handleDisconnect()
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        connection?.cancel()
        connection = nil
        restartPending = false
        connected = false
        cameraImage = nil
        monitorHost = nil
    }

    private func connect(to endpoint: NWEndpoint) {
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)

        let connection = NWConnection(to: endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, connection === self.connection else { return }
                switch state {
                case .ready:
                    self.connected = true
                    self.monitorHost = Self.hostAddress(of: connection)
                    self.receive(on: connection)
                case .failed, .waiting:
                    self.handleDisconnect()
                default:
                    break
                }
            }
        }
        self.connection = connection
        connection.start(queue: .main)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] content, _, _, error in
            MainActor.assumeIsolated {
                guard let self, let connection, connection === self.connection else { return }
                // Ask for the next message before doing any work, so a shot isn't held
                // behind a camera frame that is still being decoded.
                if error == nil {
                    self.receive(on: connection)
                }
                if let content {
                    self.handle(content)
                }
                if error != nil {
                    self.handleDisconnect()
                }
            }
        }
    }

    /// Asks the monitor to enter or leave chipping mode. The published value updates immediately;
    /// the next hello or shot_mode message from the monitor is what confirms it.
    func setChipMode(_ on: Bool) {
        chipMode = on
        guard let connection else {
            print("Chip mode command not sent: launch monitor is not connected.")
            return
        }
        let payload: [String: Any] = ["cmd": "chip", "on": on]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            print("Chip mode command not sent: could not encode the command.")
            return
        }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "chip", metadata: [meta])
        connection.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] error in
            if let error {
                print("Chip mode command failed: \(error)")
            }
            _ = self
        })
    }

    private func handle(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let type = json["type"] as? String
        // The monitor reports chipping mode on connect and whenever the mode changes.
        // Update chipMode directly so this never echoes a command back to the monitor.
        if type == "hello" || type == "shot_mode" {
            chipMode = (json["shot_mode"] as? String == "chip")
            return
        }
        if type == "camera_frame" {
            decodeCameraFrame(json)
            return
        }
        // On connect the monitor sends the shots it already has.
        if type == "recent", let recent = json["shots"] as? [[String: Any]] {
            for item in recent {
                accept(item, isLive: false)
            }
            return
        }
        // A shot is anything the monitor labels as a shot or a result, or an unlabeled
        // message that carries shot numbers. Camera frames are handled above.
        let shotTypes: Set<String> = ["shot", "metrics", "result", "shot_result"]
        guard type == nil || shotTypes.contains(type ?? "") else { return }
        accept(json)
    }

    private func accept(_ json: [String: Any], isLive: Bool = true) {
        let nextNumber = (shots.map(\.shot).max() ?? 0) + 1
        guard var shot = Shot(json: json, fallbackShot: nextNumber) else { return }
        shot.flightShotData = shot.reportedFlight()
        let isCorrection = shots.first?.shot == shot.shot && Date().timeIntervalSince(lastAcceptedAt) < 5
        lastAcceptedAt = Date()
        if let index = shots.firstIndex(where: { $0.shot == shot.shot }) {
            shots.remove(at: index)
        }
        shots.insert(shot, at: 0)
        if isLive && !isCorrection {
            liveShots.send(shot)
        } else if isLive && isCorrection, let carry = shot.carry_yds, carry > 0 {
            distanceUpdates.send((carry, shot.total_yds ?? 0))
        }
    }

    #if DEBUG
    /// Sends a random plausible shot for the distance to `liveShots`, without the monitor.
    /// It is not added to `shots`, so test shots stay out of the shot list.
    func simulateShot(yards: Double) {
        let clubs: [(mph: Double, launch: Double, spin: Double?)] = [
            (165, 12, 2600), (145, 14, 3500), (120, 16, 7000), (102, 24, 9000), (80, 28, 8000),
            (60, 33, 6500), (50, 37, nil), (41, 39, nil), (32, 37, nil), (24, 35, nil), (16, 35, nil)
        ]
        let target = yards * HoleLayout.metersPerYard
        let club = clubs.min { a, b in
            func miss(_ club: (mph: Double, launch: Double, spin: Double?)) -> Double {
                let input = ShotInput(ballMph: club.mph, launchDeg: club.launch, spinRpm: club.spin)
                return abs(BallFlightSimulator.simulate(input, from: .zero, aimHeading: 0) { _ in .fairway }.carryMeters - target)
            }
            return miss(a) < miss(b)
        } ?? clubs[0]
        var json: [String: Any] = [
            "type": "shot",
            "ball_mph": club.mph * Double.random(in: 0.94...1.04),
            "launch_deg": club.launch + Double.random(in: -2...2),
            "direction_deg": Double.random(in: -4...4)
        ]
        json["spin_rpm"] = club.spin
        json["club_mph"] = (json["ball_mph"] as? Double ?? club.mph) / 1.45
        guard let shot = Shot(json: json, fallbackShot: (shots.map(\.shot).max() ?? 0) + 1) else { return }
        liveShots.send(shot)
    }
    #endif

    private func decodeCameraFrame(_ json: [String: Any]) {
        guard let base64 = json["image"] as? String else { return }
        let connection = self.connection
        Task { [weak self] in
            let imageData = await Task.detached(priority: .userInitiated) {
                Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
            }.value
            guard let self, let imageData, let image = UIImage(data: imageData),
                  self.connection === connection else { return }
            self.cameraImage = image
        }
    }

    /// Numeric address of the shot connection, or nil if it hasn't resolved yet.
    private static func addressWithoutInterface(_ text: String) -> String {
        let bare = text.split(separator: "%").first.map(String.init) ?? text
        if bare.hasPrefix("["), bare.hasSuffix("]") {
            return String(bare.dropFirst().dropLast())
        }
        return bare
    }

    private static func hostAddress(of connection: NWConnection) -> String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case .ipv4(let address):
            // The address description can include the interface, as in 192.168.1.103%en0.
            // A URL cannot use that form, so keep only the numeric address.
            return Self.addressWithoutInterface("\(address)")
        case .ipv6(let address):
            let bare = Self.addressWithoutInterface("\(address)")
            return "[\(bare)]"
        case .name(let name, _):
            return name
        @unknown default:
            return nil
        }
    }

    private func handleDisconnect() {
        connected = false
        cameraImage = nil
        monitorHost = nil
        connection?.cancel()
        connection = nil

        guard !restartPending else { return }
        restartPending = true
        browser?.cancel()
        browser = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.restartPending else { return }
                self.restartPending = false
                self.start()
            }
        }
    }
}

extension LaunchMonitorLink.Shot {
    /// Copies the monitor's numbers into `ShotData`. Missing values stay missing.
    fileprivate func reportedFlight() -> ShotData {
        ShotData(
            ballSpeedMph: ball_mph ?? 0,
            clubSpeedMph: club_mph ?? 0,
            launchAngleDeg: launch_deg ?? 0,
            azimuthDeg: direction_deg ?? 0,
            spinRateRpm: Int((spin_rpm ?? 0).rounded()),
            spinAxisDeg: spin_axis_deg ?? 0,
            carryYards: carry_yds ?? 0,
            totalYards: total_yds,
            attackAngleDeg: attack_deg,
            clubPathDeg: club_path_deg,
            faceToPathDeg: face_to_path_deg,
            apexYards: apex_yds,
            offlineYards: curve_yds,
            smash: smash,
            reportsMeasuredValues: true,
            carryWasProvided: carry_yds != nil,
            launchWasProvided: launch_deg != nil
        )
    }
}
