import Combine
import Foundation
import Network
import SwiftUI
import UIKit

/// Listens for shots and alignment camera frames from the launch monitor that advertises
/// `_golfshot._tcp` over Bonjour. Receive-only: nothing is ever sent back to the monitor.
final class LaunchMonitorLink: ObservableObject {
    struct Shot: Decodable, Identifiable {
        let shot: Int
        let time: String
        let ball_mph: Double?
        let club_mph: Double?
        let launch_deg: Double?
        /// Positive is right of target, negative is left.
        let direction_deg: Double?
        /// Optional: when the monitor measures spin, carry uses it instead of a typical spin.
        let spin_rpm: Double?
        /// Optional: positive curves the ball right.
        let spin_axis_deg: Double?

        /// Simulated once on arrival; nil when ball speed or launch angle wasn't measured.
        fileprivate(set) var flightShotData: ShotData?

        var id: String { "\(time)-\(shot)" }

        private enum CodingKeys: String, CodingKey {
            case shot, time, ball_mph, club_mph, launch_deg, direction_deg, spin_rpm, spin_axis_deg
        }
    }

    private struct Envelope: Decodable {
        let type: String?
    }

    /// `{"type":"camera_frame","image":"<base64 JPEG>"}`
    private struct CameraFrame: Decodable {
        let image: String
    }

    @Published var connected = false
    @Published var shots: [Shot] = []
    @Published var cameraImage: UIImage?
    /// Range altitude used for carry; changing it re-simulates every shot.
    @Published var elevationFeet: Double = UserDefaults.standard.double(forKey: LaunchMonitorLink.elevationKey) {
        didSet {
            guard elevationFeet != oldValue else { return }
            UserDefaults.standard.set(elevationFeet, forKey: Self.elevationKey)
            shots = shots.map { shot in
                var shot = shot
                shot.flightShotData = shot.simulatedFlight(elevationFeet: elevationFeet)
                return shot
            }
        }
    }

    private static let elevationKey = "rangeElevationFeet"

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
                if let content {
                    self.handle(content)
                }
                if error == nil {
                    self.receive(on: connection)
                } else {
                    self.handleDisconnect()
                }
            }
        }
    }

    private func handle(_ data: Data) {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return }
        switch envelope.type {
        case "shot":
            guard var shot = try? decoder.decode(Shot.self, from: data) else { return }
            shot.flightShotData = shot.simulatedFlight(elevationFeet: elevationFeet)
            shots.insert(shot, at: 0)
        case "camera_frame":
            guard let frame = try? decoder.decode(CameraFrame.self, from: data),
                  let imageData = Data(base64Encoded: frame.image, options: .ignoreUnknownCharacters),
                  let image = UIImage(data: imageData) else { return }
            cameraImage = image
        default:
            break
        }
    }

    private func handleDisconnect() {
        connected = false
        cameraImage = nil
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
    /// Simulates the flight and packages it as the app's `ShotData`.
    /// Direction and spin axis default to straight; unmeasured spin is estimated.
    fileprivate func simulatedFlight(elevationFeet: Double) -> ShotData? {
        guard let ballMph = ball_mph, ballMph > 0, let launchDeg = launch_deg else { return nil }
        let measuredSpin = spin_rpm.flatMap { $0 > 0 ? $0 : nil }
        let spin = measuredSpin
            ?? BallFlightModel.estimatedSpinRpm(ballMph: ballMph, clubMph: club_mph, launchDeg: launchDeg)
        let flight = BallFlightModel.simulate(
            ballMph: ballMph,
            launchDeg: launchDeg,
            directionDeg: direction_deg ?? 0,
            spinRpm: spin,
            spinAxisDeg: spin_axis_deg ?? 0,
            elevationFeet: elevationFeet
        )
        guard flight.carryYards > 0 else { return nil }
        return ShotData(
            ballSpeedMph: ballMph,
            clubSpeedMph: club_mph ?? 0,
            launchAngleDeg: launchDeg,
            azimuthDeg: direction_deg ?? 0,
            spinRateRpm: Int(spin.rounded()),
            spinAxisDeg: spin_axis_deg ?? 0,
            carryYards: flight.carryYards,
            apexYards: flight.apexYards,
            offlineYards: flight.offlineYards
        )
    }
}
