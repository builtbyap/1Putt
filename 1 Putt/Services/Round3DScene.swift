import Combine
import CoreGraphics
import Foundation
import RealityKit
import UIKit
import simd

/// Draws the round. Each frame it reads the view model, moves the ball and aim line, and
/// steers the camera. It never decides gameplay.
final class Round3DScene: ObservableObject {
    private enum Shot: Equatable {
        case intro, address, follow, landing, green, overhead
    }

    private struct Pose {
        var eye: SIMD3<Float>
        var target: SIMD3<Float>
        var up = SIMD3<Float>(0, 1, 0)
    }

    static let fieldOfView: Float = 60
    /// The ball is drawn larger with distance so it never drops below a few pixels.
    private static let ballApparentSize: Float = 0.0035

    let root = Entity()
    let environment: EnvironmentResource?
    var viewSize = CGSize(width: 390, height: 844)
    /// Hole view zoom and pan, driven by gestures.
    var zoom: Float = 1
    var pan = SIMD2<Float>.zero

    let model: Round3DViewModel
    private let builder: Course3DBuilder
    private let camera = PerspectiveCamera()
    private let ball: ModelEntity
    private let aimLine: ModelEntity
    private let target = Entity()
    private let targetPost: ModelEntity
    private let targetHead: ModelEntity
    /// The flagstick is too thin to see from straight above, so the hole view gets a dot.
    private let pinDot: ModelEntity
    private var course: Course3D?
    private var loadedHole: Int?
    /// Tufts on screen, for the debug overlay.
    @Published private(set) var tuftCount = 0
    /// Flat paint-map colors, for checking the fairway against the mapping.
    @Published var showsPaintMap = false {
        didSet { course?.setPaintMapDebug(showsPaintMap) }
    }

    private var shot = Shot.intro
    private var pose = Pose(eye: SIMD3(0, 30, 30), target: .zero)
    private var needsCut = true
    private var clock = 0.0
    private var playingFlight = 0

    init(model: Round3DViewModel) {
        self.model = model
        let place = CourseTrees.coordinate(of: model.course)
        builder = Course3DBuilder(courseID: model.course.osmId, latitude: place?.latitude, longitude: place?.longitude)
        environment = Self.sky()

        camera.camera.fieldOfViewInDegrees = Self.fieldOfView
        camera.camera.near = 0.1
        camera.camera.far = 3000

        var white = PhysicallyBasedMaterial()
        white.baseColor = .init(tint: .white)
        white.roughness = 0.4
        white.metallic = 0.0
        ball = ModelEntity(mesh: .generateSphere(radius: Float(BallFlightSimulator.ballRadius)), materials: [white])
        aimLine = ModelEntity(
            mesh: .generateBox(width: 0.02, height: 0.005, depth: 1),
            materials: [UnlitMaterial(color: .white)]
        )
        let markerColor = UnlitMaterial(color: UIColor(red: 1, green: 0.6, blue: 0.1, alpha: 1))
        targetPost = ModelEntity(mesh: .generateCylinder(height: 3, radius: 0.04), materials: [markerColor])
        targetPost.position.y = 1.5
        targetHead = ModelEntity(mesh: .generateSphere(radius: 0.35), materials: [markerColor])
        target.addChild(targetPost)
        target.addChild(targetHead)

        pinDot = ModelEntity(
            mesh: .generateSphere(radius: 0.5),
            materials: [UnlitMaterial(color: UIColor(red: 0.90, green: 0.10, blue: 0.16, alpha: 1))]
        )

        let sun = DirectionalLight()
        sun.light.intensity = 4500
        sun.light.color = UIColor(red: 1, green: 0.96, blue: 0.88, alpha: 1)
        var shadow = DirectionalLightComponent.Shadow()
        shadow.shadowProjection = .automatic(maximumDistance: 120)
        sun.components.set(shadow)
        // Shadows of the ball and flag fall the same way as the painted ones of the trees.
        let slope = SIMD2<Float>(GroundPainter.shadowSlope) * 90
        sun.look(at: .zero, from: SIMD3(-slope.x, 90, -slope.y), relativeTo: nil)

        for entity in [camera, ball, aimLine, target, pinDot, sun] as [Entity] { root.addChild(entity) }
    }

    func update(deltaTime: Double) {
        // A long stall, such as returning from the background, shouldn't skip the flight.
        let step = min(deltaTime, 0.1)
        loadHoleIfNeeded()

        if model.phase == .flying, let flight = model.flight {
            if playingFlight != model.flightNumber {
                playingFlight = model.flightNumber
                clock = 0
            }
            clock += step
            placeBall(flight.position(at: clock))
            if clock > flight.duration + 0.7 { model.flightDidFinish() }
        } else if model.phase == .result, let flight = model.flight {
            placeBall(flight.rest)
        } else {
            placeBall(ground(model.ball))
        }
        moveCamera(step)
        placeAim()
        course?.forest.update(eye: pose.eye, subject: ball.position, overhead: shot == .overhead)
        let resting = model.phase != .flying
        course?.tufts.update(
            ball: ball.position,
            camera: pose.eye,
            resting: resting,
            inRough: model.lie == .rough
        )
        let count = course?.tufts.shownCount ?? 0
        if count != tuftCount { tuftCount = count }
    }

    // MARK: - Course

    private func loadHoleIfNeeded() {
        let hole = model.hole
        guard loadedHole != hole.number else { return }
        loadedHole = hole.number
        course?.root.removeFromParent()
        course = nil
        needsCut = true
        zoom = 1
        pan = .zero
        let next = model.isLastHole ? nil : model.holes[model.holeIndex + 1]
        builder.keepOnly(Set([hole.number, next?.number].compactMap { $0 }))
        Task { [weak self, builder] in
            do {
                let course = try await builder.course(for: hole)
                guard let self, self.loadedHole == hole.number else { return }
                self.root.addChild(course.root)
                self.course = course
                course.setPaintMapDebug(self.showsPaintMap)
            } catch {
                print("Couldn't build hole \(hole.number): \(error)")
            }
            // Have the next hole ready before this one is finished.
            if let next { _ = try? await builder.course(for: next) }
        }
    }

    // MARK: - Placement

    private func ground(_ point: HoleLayout.Point) -> SIMD3<Double> {
        if let green = course?.greenSurface?.height(atX: Float(point.x), z: Float(point.y)) {
            return SIMD3(point.x, Double(green), point.y)
        }
        let pad = TeeBoxShape.standingOffset(at: point, boxes: TeeBoxShape.boxes(for: model.layout))
        let height = Double(model.terrain.height(atX: Float(point.x), z: Float(point.y)) + pad)
        return SIMD3(point.x, height, point.y)
    }

    private func placeBall(_ position: SIMD3<Double>) {
        var place = SIMD3<Float>(position)
        if let green = course?.greenSurface?.height(atX: place.x, z: place.z), place.y < green {
            place.y = green
        }
        let radius = Float(BallFlightSimulator.ballRadius)
        let size = max(1, simd_distance(place, pose.eye) * Self.ballApparentSize / radius)
        place.y += radius * size
        ball.position = place
        ball.scale = SIMD3(repeating: size)
    }

    private func placeAim() {
        pinDot.isEnabled = shot == .overhead
        if pinDot.isEnabled {
            pinDot.position = SIMD3<Float>(ground(model.layout.pin))
            pinDot.scale = SIMD3(repeating: pose.eye.y / 60)
        }

        let visible = model.phase == .address
        aimLine.isEnabled = visible
        target.isEnabled = visible
        guard visible else { return }
        let length = Float(model.aimReachMeters)
        let direction = SIMD2<Float>(HoleLayout.direction(heading: model.aimHeading))
        let start = SIMD3<Float>(ground(model.ball))
        let end: SIMD2<Float>
        if let fairway = model.fairwayTarget {
            end = SIMD2(Float(fairway.x), Float(fairway.y))
        } else {
            end = SIMD2(start.x, start.z) + direction * length
        }
        let overhead = shot == .overhead
        let width: Float = overhead ? max(1, pose.eye.y * 0.12) : 1

        // Level, and from a bunker it starts where the sand meets the grass.
        var begin: Float = 0
        while begin < length / 2, model.terrain.height(atX: start.x + direction.x * begin, z: start.z + direction.y * begin) < -0.05 {
            begin += 0.25
        }
        let middle = SIMD2(start.x, start.z) + direction * (begin + length) / 2
        let height = max(start.y, model.terrain.height(atX: end.x, z: end.y), 0) + 0.05
        aimLine.position = SIMD3(middle.x, height, middle.y)
        aimLine.orientation = simd_quatf(angle: Float(-model.aimHeading), axis: SIMD3(0, 1, 0))
        aimLine.scale = SIMD3(width, 1, max(length - begin, 0.1))

        let place = SIMD3(end.x, model.terrain.height(atX: end.x, z: end.y), end.y)
        target.position = place
        let size = min(max(simd_distance(place, pose.eye) / 60, 0.25), 5)
        target.scale = SIMD3(repeating: size)
        // At the pin the flagstick already marks the spot, so the marker floats above it.
        let atPin = simd_distance(end, SIMD2<Float>(model.layout.pin)) < 3
        targetPost.isEnabled = !atPin
        targetHead.position.y = atPin ? max(3.2, 2.7 / size + 0.35) : 3.2
    }

    // MARK: - Camera

    private func moveCamera(_ step: Double) {
        let wanted = currentShot()
        let next = goal(for: wanted)
        // The landing view is a cut. So is anything into or out of the straight-down view,
        // where blending the up direction would roll the picture.
        if wanted != shot {
            if wanted == .landing || wanted == .overhead || shot == .overhead { needsCut = true }
            shot = wanted
        }
        if needsCut {
            pose = next
            needsCut = false
        } else {
            let blend = Float(1 - exp(-step * (shot == .address ? 5 : 3)))
            pose.eye += (next.eye - pose.eye) * blend
            pose.target += (next.target - pose.target) * blend
            pose.up = next.up
        }
        // The ground can rise behind a ball in a bunker.
        pose.eye.y = max(pose.eye.y, model.terrain.height(atX: pose.eye.x, z: pose.eye.z) + 0.6)
        camera.look(at: pose.target, from: pose.eye, upVector: pose.up, relativeTo: nil)
    }

    private func currentShot() -> Shot {
        if model.showsHoleView { return .overhead }
        switch model.phase {
        case .intro: return .intro
        case .address: return .address
        case .flying:
            guard let flight = model.flight else { return .address }
            if clock < flight.landingTime { return .follow }
            // Stay with the ball while it is still hopping, then cut to the roll.
            let place = flight.position(at: clock)
            let ground = Double(model.terrain.height(atX: Float(place.x), z: Float(place.z)))
            return place.y > ground + 0.12 ? .follow : .landing
        case .result:
            return (model.lastOutcome?.putts ?? 0) > 0 ? .green : .landing
        case .holeSummary, .scorecard: return .green
        }
    }

    private func goal(for shot: Shot) -> Pose {
        let up = SIMD3<Float>(0, 1, 0)
        let origin = SIMD3<Float>(ground(model.ball))
        let aim = SIMD2<Float>(HoleLayout.direction(heading: model.aimHeading))
        let forward = SIMD3(aim.x, 0, aim.y)
        let pin = SIMD3<Float>(ground(model.layout.pin))

        switch shot {
        case .intro:
            return Pose(eye: origin - forward * 30 + up * 28, target: origin + (pin - origin) * 0.45)
        case .address:
            return Pose(eye: origin - forward * 3 + up * 1.7, target: origin + forward * 9 + up * 0.35)
        case .follow:
            let flying = ball.position
            return Pose(eye: flying - forward * 11 + up * 3.5, target: flying + forward * 6)
        case .landing:
            guard let flight = model.flight else { return pose }
            let landing = SIMD3<Float>(flight.landing), rest = SIMD3<Float>(flight.rest)
            let middle = (landing + rest) / 2
            let spread = simd_distance(landing, rest)
            let side = SIMD3(-forward.z, 0, forward.x)
            return Pose(eye: middle - forward * (6 + spread * 0.7) + side * 3 + up * (2.6 + spread * 0.18), target: middle)
        case .green:
            let offset = SIMD3(origin.x - pin.x, 0, origin.z - pin.z)
            let back = simd_length(offset) > 0.5 ? simd_normalize(offset) : -forward
            // Aimed short of the pin, which puts the pin above the summary card.
            return Pose(eye: pin + back * 17 + up * 24, target: pin + back * 6.5)
        case .overhead:
            return overhead(pin: pin, ball: origin)
        }
    }

    /// Straight down with the green at the top, fitted to the tee, pin and ball. The top
    /// fifth of the screen is left clear for the score bar.
    private func overhead(pin: SIMD3<Float>, ball: SIMD3<Float>) -> Pose {
        let tee = SIMD3<Float>(ground(model.layout.tee))
        let low = simd_min(simd_min(tee, pin), ball), high = simd_max(simd_max(tee, pin), ball)
        let slope = tan(Self.fieldOfView * .pi / 360)
        let aspect = Float(max(viewSize.width, 1) / max(viewSize.height, 1))
        let fitted = max((high.z - low.z + 40) / 2 / (slope * 0.75), (high.x - low.x + 70) / 2 / (slope * aspect))
        let height = max(fitted / zoom, 15)
        let shift = height * slope * 0.15
        let center = SIMD3((low.x + high.x) / 2 + pan.x, 0, (low.z + high.z) / 2 - shift + pan.y)
        return Pose(eye: center + SIMD3(0, height, 0), target: center, up: SIMD3(0, 0, -1))
    }

    /// Moves the hole view with the finger, so the ground stays under it.
    func panHoleView(by translation: CGSize) {
        let metersPerPoint = 2 * pose.eye.y * tan(Self.fieldOfView * .pi / 360) / Float(max(viewSize.height, 1))
        pan -= SIMD2(Float(translation.width), Float(translation.height)) * metersPerPoint
        pan = simd_clamp(pan, SIMD2(repeating: -400), SIMD2(repeating: 400))
        needsCut = true
    }

    func zoomHoleView(to value: Float) {
        zoom = min(max(value, 0.6), 12)
        needsCut = true
    }

    // MARK: - Sky

    /// Sky-blue gradient used for the background and as the ambient light. The lower half
    /// matches the rough, so the edge of the ground blends into the horizon.
    private static func sky() -> EnvironmentResource? {
        let width = 512, height = 256
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let elevation = 1 - 2 * Double(y) / Double(height - 1)
            let color: SIMD3<Double>
            if elevation >= 0 {
                let blend = min(1, elevation * 2.2)
                color = SIMD3(0.74, 0.86, 0.95) * (1 - blend) + SIMD3(0.33, 0.60, 0.90) * blend
            } else {
                color = SIMD3(0.24, 0.38, 0.19)
            }
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(color.x * 255)
                pixels[offset + 1] = UInt8(color.y * 255)
                pixels[offset + 2] = UInt8(color.z * 255)
            }
        }
        guard let image = CGImage.rgba(pixels, width: width, height: height) else { return nil }
        return try? EnvironmentResource(equirectangular: image)
    }
}
