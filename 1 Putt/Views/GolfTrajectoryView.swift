import SwiftUI
import SceneKit

struct GolfTrajectoryView: View {
    var shot: ShotData?
    /// Whether the newest shot was measured in chip mode. Drawing math does not use this.
    var isChip: Bool = false

    var body: some View {
        SceneView(
            scene: createScene(for: shot),
            pointOfView: nil,
            options: [.allowsCameraControl, .autoenablesDefaultLighting]
        )
        .frame(height: 260)
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color(.separator), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 5)
        .accessibilityValue(isChip ? "Chip" : "Full shot")
    }

    private func createScene(for shot: ShotData?) -> SCNScene {
        let scene = SCNScene()

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.position = SCNVector3(x: 0, y: 4, z: -12)
        cameraNode.look(at: SCNVector3(0, 0, 40))
        scene.rootNode.addChildNode(cameraNode)

        let groundGeometry = SCNPlane(width: 80, height: 300)
        let groundNode = SCNNode(geometry: groundGeometry)
        groundNode.transform = SCNMatrix4MakeRotation(-.pi / 2, 1, 0, 0)
        groundNode.geometry?.firstMaterial?.diffuse.contents = UIColor(red: 0.15, green: 0.45, blue: 0.22, alpha: 1.0)
        scene.rootNode.addChildNode(groundNode)

        let teeNode = SCNNode(geometry: SCNSphere(radius: 0.25))
        teeNode.geometry?.firstMaterial?.diffuse.contents = UIColor.white
        teeNode.position = SCNVector3(0, 0.2, 0)
        scene.rootNode.addChildNode(teeNode)

        if let shot = shot, shot.hasRecordedFlight {
            let trajectoryNode = createBallFlightNode(for: shot)
            scene.rootNode.addChildNode(trajectoryNode)
        }

        return scene
    }

    private func createBallFlightNode(for shot: ShotData) -> SCNNode {
        let parentNode = SCNNode()

        let targetDistance = min(max(CGFloat(shot.carryYards), 50.0), 320.0)
        let launchAngleRad = Float(shot.launchAngleDeg) * .pi / 180.0
        let azimuthRad = Float(shot.azimuthDeg) * .pi / 180.0
        let spinAxisRad = Float(shot.spinAxisDeg) * .pi / 180.0

        let ballNode = SCNNode(geometry: SCNSphere(radius: 0.35))
        ballNode.geometry?.firstMaterial?.diffuse.contents = UIColor.white
        parentNode.addChildNode(ballNode)

        let animationDuration: TimeInterval = 2.5
        var keyframePositions: [NSValue] = []
        var keyframeTimes: [NSNumber] = []

        let steps = 50
        for i in 0...steps {
            let t = Float(i) / Float(steps)

            // Z-Axis (Forward Distance)
            let z = Float(targetDistance) * t

            // Y-Axis (Vertical Parabola)
            let peakHeight = Float(targetDistance) * 0.32 * sin(launchAngleRad)
            let y = max(0.2, peakHeight * sin(t * .pi))

            // X-Axis (Horizontal Position + Curve)
            // 1. Initial push/pull based on Azimuth
            var x = z * tan(azimuthRad)

            // 2. Magnus Effect (Aerodynamic curve)
            // A negative spin axis (tilted left) produces a draw.
            // The curve compounds exponentially as the ball travels (t^2).
            let curveIntensity = Float(targetDistance) * 0.15 * sin(spinAxisRad)
            x += curveIntensity * pow(t, 2)

            keyframePositions.append(NSValue(scnVector3: SCNVector3(x, y, z)))
            keyframeTimes.append(NSNumber(value: Double(t) * animationDuration))
        }

        let positionAnimation = CAKeyframeAnimation(keyPath: "position")
        positionAnimation.values = keyframePositions
        positionAnimation.keyTimes = keyframeTimes
        positionAnimation.duration = animationDuration
        positionAnimation.repeatCount = .infinity

        ballNode.addAnimation(positionAnimation, forKey: "ballFlight")

        return parentNode
    }
}
