import CoreGraphics
import Foundation
import simd

/// Where rough tufts stand. The same world cell always grows the same tuft, and the paint
/// map keeps them off the cut grass.
nonisolated enum RoughScatter {
    static let density: Float = 1.2
    static let fullMeters: Float = 25
    static let fadeMeters: Float = 40
    static let clearanceMeters: Float = 1.5
    static let cap = 1_500
    static let cellMeters: Float = 0.5
    static let sinkMeters: Float = 0.01
    static let scaleRange: ClosedRange<Float> = 0.7...1.4

    struct Tuft: Equatable {
        var x: Float
        var z: Float
        var yaw: Float
        var scale: Float
    }

    struct PaintMap {
        var pixels: [UInt8]
        var width: Int
        var height: Int
        var bounds: CGRect

        init(image: GroundPainter.Image, bounds: CGRect) {
            width = image.width
            height = image.height
            self.bounds = bounds
            pixels = image.pixels
        }

        func sample(atX x: Float, z: Float) -> (fairway: UInt8, firstCut: UInt8, painted: UInt8) {
            guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return (0, 0, 0) }
            let u = (Double(x) - bounds.minX) / bounds.width
            let v = (Double(z) - bounds.minY) / bounds.height
            guard (0..<1).contains(u), (0..<1).contains(v) else { return (0, 0, 0) }
            let column = min(width - 1, max(0, Int(u * Double(width))))
            let row = min(height - 1, max(0, Int(v * Double(height))))
            let i = (row * width + column) * 4
            return (pixels[i], pixels[i + 1], pixels[i + 2])
        }

        func surface(atX x: Float, z: Float) -> UInt8 {
            let sample = sample(atX: x, z: z)
            if sample.painted > 127 { return GroundPainter.Surface.green.rawValue }
            if sample.fairway > 127 { return GroundPainter.Surface.fairway.rawValue }
            if sample.firstCut > 127 { return GroundPainter.Surface.rough.rawValue }
            return GroundPainter.Surface.rough.rawValue
        }

        func isRough(atX x: Float, z: Float) -> Bool {
            let sample = sample(atX: x, z: z)
            return sample.painted < 128 && sample.fairway < 128 && sample.firstCut < 128
        }

        /// True when no fairway, first cut, green or sand lies within `meters`.
        func clearOfCuts(atX x: Float, z: Float, meters: Float = RoughScatter.clearanceMeters) -> Bool {
            let step = Float(GroundPainter.metersPerPixel)
            let reach = Int((meters / step).rounded(.up))
            let limit = meters * meters
            for row in -reach...reach {
                for column in -reach...reach {
                    let dx = Float(column) * step, dz = Float(row) * step
                    guard dx * dx + dz * dz <= limit else { continue }
                    let sample = sample(atX: x + dx, z: z + dz)
                    if sample.fairway > 127 || sample.painted > 127 { return false }
                }
            }
            return true
        }
    }

    /// Tufts around the ball and the camera. Nearer tufts win when the cap is reached.
    static func tufts(paint: PaintMap, ball: SIMD2<Float>, camera: SIMD2<Float>) -> [Tuft] {
        let reach = fadeMeters
        let minX = min(ball.x, camera.x) - reach
        let maxX = max(ball.x, camera.x) + reach
        let minZ = min(ball.y, camera.y) - reach
        let maxZ = max(ball.y, camera.y) + reach
        let firstColumn = Int(floor(minX / cellMeters))
        let lastColumn = Int(floor(maxX / cellMeters))
        let firstRow = Int(floor(minZ / cellMeters))
        let lastRow = Int(floor(maxZ / cellMeters))

        var found: [(tuft: Tuft, distance: Float)] = []
        found.reserveCapacity(cap)
        for row in firstRow...lastRow {
            for column in firstColumn...lastColumn {
                var random = SeededRandom(seed: hash(column, row))
                let x = (Float(column) + Float.random(in: 0..<1, using: &random)) * cellMeters
                let z = (Float(row) + Float.random(in: 0..<1, using: &random)) * cellMeters
                let point = SIMD2(x, z)
                let distance = min(simd_distance(point, ball), simd_distance(point, camera))
                let chance = density * cellMeters * cellMeters * fade(distance)
                guard chance > 0, Float.random(in: 0..<1, using: &random) < chance else { continue }
                guard paint.isRough(atX: x, z: z), paint.clearOfCuts(atX: x, z: z) else { continue }
                let yaw = Float.random(in: 0..<(2 * .pi), using: &random)
                let scale = Float.random(in: scaleRange, using: &random)
                found.append((Tuft(x: x, z: z, yaw: yaw, scale: scale), distance))
            }
        }
        if found.count > cap {
            found.sort { $0.distance < $1.distance }
            found.removeSubrange(cap...)
        }
        return found.map(\.tuft)
    }

    static func fade(_ distance: Float) -> Float {
        if distance <= fullMeters { return 1 }
        if distance >= fadeMeters { return 0 }
        return (fadeMeters - distance) / (fadeMeters - fullMeters)
    }

    /// Tufts hidden while the ball sits in the rough, and the ring that replaces them.
    static let lieHideMeters: Float = 0.15
    static let lieRingInner: Float = 0.06
    static let lieRingOuter: Float = 0.12

    static func lieRing(around ball: SIMD2<Float>) -> [Tuft] {
        var random = SeededRandom(seed: hash(Int(ball.x * 100), Int(ball.y * 100)) ^ 0xA5A5_A5A5)
        let count = 3 + Int(random.next() % 3)
        return (0..<count).map { index in
            let base = Float(index) / Float(count) * 2 * .pi
            let yaw = base + Float.random(in: -0.25...0.25, using: &random)
            let radius = Float.random(in: lieRingInner...lieRingOuter, using: &random)
            return Tuft(
                x: ball.x + cos(yaw) * radius,
                z: ball.y + sin(yaw) * radius,
                yaw: Float.random(in: 0..<(2 * .pi), using: &random),
                scale: Float.random(in: scaleRange, using: &random)
            )
        }
    }

    private static func hash(_ column: Int, _ row: Int) -> UInt64 {
        var value = UInt64(bitPattern: Int64(column)) &* 0x9E37_79B9_7F4A_7C15
        value ^= UInt64(bitPattern: Int64(row)) &* 0xBF58_476D_1CE4_E5B9
        value ^= value >> 30
        value &*= 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
