import Combine
import CoreGraphics
import Foundation
import simd

/// State of a 3D round. Holds no rendering: `Round3DScene` reads it every frame and calls
/// `flightDidFinish()` when the ball has stopped on screen.
final class Round3DViewModel: ObservableObject {
    enum Phase: Equatable {
        case intro
        case address
        case flying
        /// The ball has stopped and the result is on screen.
        case result
        case holeSummary
        case scorecard
    }

    struct ShotReport: Equatable {
        var carryYards: Double
        var totalYards: Double
        var ballMph: Double
        var launchDeg: Double
        var directionDeg: Double
        var lie: Lie
        var note: String?
    }

    /// Assumed reach until the player has hit a shot this round.
    static let defaultCarryYards = 200.0

    let course: Course
    let holes: [Hole]
    /// The current hole's ground, with its bunkers dug out.
    private(set) var terrain: TerrainProvider

    @Published private(set) var phase: Phase = .intro
    @Published private(set) var holeIndex = 0
    @Published private(set) var scores: [HoleScore]
    @Published private(set) var ball: HoleLayout.Point
    @Published private(set) var lie: Lie = .tee
    @Published private(set) var report: ShotReport?
    @Published private(set) var message: String?
    @Published private(set) var lastShotYards: [CGPoint] = []
    @Published var showsHoleView = false
    /// Radians: 0 points up the hole frame, positive turns right.
    @Published var aimHeading: Double
    /// Fairway center for a par 4 or 5 tee shot. Nil once the player turns the aim, and on every other shot.
    @Published private(set) var fairwayTarget: HoleLayout.Point?

    private(set) var layout: HoleLayout
    private(set) var flight: FlightResult?
    private(set) var flightNumber = 0
    private(set) var lastOutcome: ShotOutcome?

    /// Zero in tests, so the flow can be stepped without waiting.
    private let pace: Double
    private var longestCarryYards: Double?
    private var pendingStep: Task<Void, Never>?
    private var pendingFade: Task<Void, Never>?

    init(course: Course, holes: [Hole], pace: Double = 1) {
        precondition(!holes.isEmpty, "A round needs at least one hole.")
        self.course = course
        self.holes = holes
        self.pace = pace
        scores = holes.map { HoleScore(number: $0.number, par: $0.par) }
        let layout = HoleLayout(hole: holes[0])
        self.layout = layout
        terrain = BunkerTerrain(layout: layout)
        ball = layout.tee
        aimHeading = 0
        setAddressAim()
    }

    var hole: Hole { holes[holeIndex] }
    var score: HoleScore { scores[holeIndex] }
    var isLastHole: Bool { holeIndex == holes.count - 1 }
    var yardsToPin: Double { simd_distance(ball, layout.pin) / HoleLayout.metersPerYard }
    /// Distance of the shot about to be played. Nil while the ball moves and between holes.
    var yardsToPlay: Double? { phase == .intro || phase == .address ? yardsToPin : nil }
    var ballYards: CGPoint { HoleLayout.yards(ball) }
    /// Finished holes only, so the total doesn't jump around mid-hole.
    var roundVersusPar: Int {
        let finished = phase == .holeSummary || phase == .scorecard ? holeIndex + 1 : holeIndex
        return RoundRules.versusPar(Array(scores.prefix(finished)))
    }

    /// Where the target marker sits: the player's longest carry this round, or the pin if that is closer.
    var estimatedCarryMeters: Double {
        min(yardsToPin, longestCarryYards ?? Self.defaultCarryYards) * HoleLayout.metersPerYard
    }

    /// How far the aim line and target sit from the ball.
    var aimReachMeters: Double {
        if let fairwayTarget { return simd_distance(ball, fairwayTarget) }
        return estimatedCarryMeters
    }

    // MARK: - Flow

    func start() {
        guard phase == .intro else { return }
        schedule(after: 3) { $0.beginPlay() }
    }

    func beginPlay() {
        guard phase == .intro else { return }
        pendingStep?.cancel()
        phase = .address
    }

    func stop() {
        pendingStep?.cancel()
        pendingFade?.cancel()
    }

    func rotateAim(by radians: Double) {
        guard phase == .address else { return }
        fairwayTarget = nil
        aimHeading += radians
    }

    /// Shots hit during a flight, its result or a summary are ignored.
    func receive(_ shot: LaunchMonitorLink.Shot) {
        guard phase == .intro || phase == .address else { return }
        guard let ballMph = shot.ball_mph, ballMph > 0 else {
            show("Shot skipped: no ball speed")
            return
        }
        guard let launch = shot.launch_deg else {
            show("Shot skipped: no launch angle")
            return
        }
        beginPlay()
        showsHoleView = false
        message = nil

        let input = ShotInput(
            ballMph: ballMph * lie.ballSpeedFactor,
            launchDeg: launch,
            directionDeg: shot.direction_deg ?? 0,
            spinRpm: shot.spin_rpm.flatMap { $0 > 0 ? $0 : nil },
            spinAxisDeg: shot.spin_axis_deg ?? 0
        )
        let layout = layout
        let result = BallFlightSimulator.simulate(input, from: ball, aimHeading: aimHeading, terrain: terrain) {
            layout.lie(at: $0)
        }
        scores[holeIndex].shots += 1
        report = nil
        pendingReport = ShotReport(
            carryYards: result.carryYards, totalYards: result.totalYards,
            ballMph: ballMph, launchDeg: launch, directionDeg: shot.direction_deg ?? 0, lie: result.lie
        )
        flight = result
        flightNumber += 1
        longestCarryYards = max(longestCarryYards ?? 0, result.carryYards)
        phase = .flying
    }

    private var pendingReport: ShotReport?

    /// Called once the ball has come to rest on screen.
    func flightDidFinish() {
        guard phase == .flying, let flight else { return }
        let outcome = RoundRules.resolve(flight, from: ball, previousLie: lie, layout: layout)
        lastOutcome = outcome
        lastShotYards = [ballYards, HoleLayout.yards(flight.restPoint)]
        scores[holeIndex].penalties += outcome.penaltyStrokes
        scores[holeIndex].putts += outcome.putts
        ball = outcome.ball
        lie = outcome.lie

        var note: String?
        switch outcome.kind {
        case .inPlay: break
        case .water: note = "Water: +1, dropped at the hazard"
        case .outOfBounds: note = "Out of bounds: +1, replay"
        case .onGreen(let putts): note = putts == 1 ? "On the green: 1 putt" : "On the green: \(putts) putts"
        }
        pendingReport?.note = note
        report = pendingReport
        fadeReport()
        phase = .result

        if case .onGreen = outcome.kind {
            schedule(after: 3) { $0.phase = .holeSummary }
        } else {
            schedule(after: outcome.kind == .inPlay ? 1.2 : 2.2) { $0.nextAddress() }
        }
    }

    func nextHole() {
        guard phase == .holeSummary else { return }
        guard !isLastHole else {
            phase = .scorecard
            return
        }
        holeIndex += 1
        layout = HoleLayout(hole: hole)
        terrain = BunkerTerrain(layout: layout)
        ball = layout.tee
        lie = .tee
        flight = nil
        lastOutcome = nil
        lastShotYards = []
        report = nil
        setAddressAim()
        phase = .intro
        start()
    }

    private func nextAddress() {
        setAddressAim()
        phase = .address
    }

    /// Par 4 and 5 tee shots aim at the middle of the fairway. Every other shot aims at the pin.
    private func setAddressAim() {
        fairwayTarget = nil
        if lie == .tee, hole.par == 4 || hole.par == 5,
           let target = layout.fairwayAimPoint(carryYards: longestCarryYards ?? Self.defaultCarryYards) {
            fairwayTarget = target
            aimHeading = HoleLayout.heading(from: ball, to: target)
            return
        }
        aimHeading = HoleLayout.heading(from: ball, to: layout.pin)
    }

    private func schedule(after seconds: Double, _ step: @escaping (Round3DViewModel) -> Void) {
        pendingStep?.cancel()
        guard pace > 0 else {
            step(self)
            return
        }
        pendingStep = Task { [weak self, pace] in
            try? await Task.sleep(for: .seconds(seconds * pace))
            guard !Task.isCancelled, let self else { return }
            step(self)
        }
    }

    private func fadeReport() {
        pendingFade?.cancel()
        pendingFade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.report = nil
        }
    }

    private func show(_ text: String) {
        message = text
        pendingFade?.cancel()
        pendingFade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}
