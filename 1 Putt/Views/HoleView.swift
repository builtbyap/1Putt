import SwiftUI

struct HoleView: View {
    let hole: Hole
    var courseName: String = ""
    /// Off while the 3D round is open, so its shots don't also move this ball.
    var tracksShots = true

    @EnvironmentObject private var link: LaunchMonitorLink
    @State private var ball: CGPoint = .zero
    @State private var lastShotPath: [CGPoint] = []
    @State private var appliedShotID: String?

    private var yardsToPin: Double {
        hypot(hole.pin.x - ball.x, hole.pin.y - ball.y)
    }

    var body: some View {
        VStack(spacing: 8) {
            header
            HoleCanvas(hole: hole, ball: ball, lastShotPath: lastShotPath)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)

            Text("© OpenStreetMap contributors")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
        }
        .onAppear {
            link.start()
            resetBall()
        }
        .onChange(of: hole.number) { _, _ in
            resetBall()
        }
        .onChange(of: link.shots.first?.id) { _, _ in
            applyLatestShot()
        }
        .autoChipping(yards: tracksShots ? yardsToPin : nil)
        .onDisappear {
            // Leave the monitor ready for full shots when a chip was up next.
            if tracksShots, link.chipMode, RoundRules.isChip(yards: yardsToPin) { link.setChipMode(false) }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(courseName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Hole \(hole.number)")
                    .font(.title2.weight(.bold))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("Par \(hole.par)")
                    .font(.headline)
                Text(String(format: "%.0f yd to pin", yardsToPin))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func resetBall() {
        ball = hole.tee
        lastShotPath = []
        appliedShotID = link.shots.first?.id
    }

    private func applyLatestShot() {
        guard let shot = link.shots.first, shot.id != appliedShotID else { return }
        appliedShotID = shot.id
        guard tracksShots else { return }
        guard let carry = shot.carry_yds else { return }
        let side = shot.curve_yds ?? 0
        let next = CGPoint(x: ball.x + side, y: ball.y + carry)
        lastShotPath = [ball, next]
        ball = next
    }
}

/// The top-down drawing of a hole. All points are in yards.
struct HoleCanvas: View {
    let hole: Hole
    let ball: CGPoint
    var lastShotPath: [CGPoint] = []
    var padding: CGFloat = 24
    /// Mapped rough can take in neighboring holes. The minimap leaves it out of the scale.
    var fitsRough = true

    var body: some View {
        Canvas { context, size in
            drawHole(context: context, size: size)
        }
        .background(Color(red: 0.18, green: 0.38, blue: 0.18))
    }

    private func drawHole(context: GraphicsContext, size: CGSize) {
        let transform = HoleCanvasTransform(hole: hole, ball: ball, path: lastShotPath, size: size, padding: padding, fitsRough: fitsRough)

        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .color(Color(red: 0.22, green: 0.42, blue: 0.20))
        )

        draw(features: hole.features, kind: .rough, color: Color(red: 0.28, green: 0.48, blue: 0.22), context: context, transform: transform)
        draw(features: hole.features, kind: .fairway, color: Color(red: 0.45, green: 0.68, blue: 0.32), context: context, transform: transform)
        draw(features: hole.features, kind: .water, color: Color(red: 0.25, green: 0.48, blue: 0.78), context: context, transform: transform)
        draw(features: hole.features, kind: .bunker, color: Color(red: 0.86, green: 0.78, blue: 0.52), context: context, transform: transform)
        draw(features: hole.features, kind: .tee, color: Color(red: 0.55, green: 0.74, blue: 0.38), context: context, transform: transform)
        draw(features: hole.features, kind: .green, color: Color(red: 0.38, green: 0.72, blue: 0.36), context: context, transform: transform)

        let pin = transform.point(hole.pin)
        var pinPath = Path()
        pinPath.move(to: CGPoint(x: pin.x, y: pin.y))
        pinPath.addLine(to: CGPoint(x: pin.x, y: pin.y - 16))
        context.stroke(pinPath, with: .color(.white), lineWidth: 1.5)
        var flag = Path()
        flag.move(to: CGPoint(x: pin.x, y: pin.y - 16))
        flag.addLine(to: CGPoint(x: pin.x + 10, y: pin.y - 12))
        flag.addLine(to: CGPoint(x: pin.x, y: pin.y - 8))
        flag.closeSubpath()
        context.fill(flag, with: .color(AppTheme.red))
        context.fill(Path(ellipseIn: CGRect(x: pin.x - 2.5, y: pin.y - 2.5, width: 5, height: 5)), with: .color(.white))

        let ballPoint = transform.point(ball)
        context.fill(
            Path(ellipseIn: CGRect(x: ballPoint.x - 5, y: ballPoint.y - 5, width: 10, height: 10)),
            with: .color(.white)
        )
        context.stroke(
            Path(ellipseIn: CGRect(x: ballPoint.x - 5, y: ballPoint.y - 5, width: 10, height: 10)),
            with: .color(.black.opacity(0.4)),
            lineWidth: 1
        )

        if lastShotPath.count >= 2 {
            var path = Path()
            path.move(to: transform.point(lastShotPath[0]))
            for point in lastShotPath.dropFirst() {
                path.addLine(to: transform.point(point))
            }
            context.stroke(path, with: .color(.yellow), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    private func draw(
        features: [Feature],
        kind: Feature.Kind,
        color: Color,
        context: GraphicsContext,
        transform: HoleCanvasTransform
    ) {
        for feature in features where feature.kind == kind && feature.polygon.count >= 3 {
            var path = Path()
            path.move(to: transform.point(feature.polygon[0]))
            for point in feature.polygon.dropFirst() {
                path.addLine(to: transform.point(point))
            }
            path.closeSubpath()
            context.fill(path, with: .color(color))
        }
    }
}

private struct HoleCanvasTransform {
    let scale: CGFloat
    let offset: CGPoint
    let height: CGFloat

    init(hole: Hole, ball: CGPoint, path: [CGPoint], size: CGSize, padding: CGFloat, fitsRough: Bool) {
        var points = [hole.tee, hole.pin, ball]
        points.append(contentsOf: path)
        // Woods can run far past the hole and would shrink it, so they don't set the scale.
        for feature in hole.features where feature.kind != .tree && feature.kind != .woods && (fitsRough || feature.kind != .rough) {
            points.append(contentsOf: feature.polygon)
        }
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        let minX = xs.min() ?? 0
        let maxX = xs.max() ?? 1
        let minY = ys.min() ?? 0
        let maxY = ys.max() ?? 1
        let width = max(maxX - minX, 1)
        let heightYards = max(maxY - minY, 1)
        let availableWidth = max(size.width - padding * 2, 1)
        let availableHeight = max(size.height - padding * 2, 1)
        let scale = min(availableWidth / width, availableHeight / heightYards)
        let drawnWidth = width * scale
        let drawnHeight = heightYards * scale
        self.scale = scale
        self.height = size.height
        self.offset = CGPoint(
            x: (size.width - drawnWidth) / 2 - minX * scale,
            y: (size.height - drawnHeight) / 2 + maxY * scale
        )
        _ = minY
    }

    func point(_ yard: CGPoint) -> CGPoint {
        CGPoint(
            x: yard.x * scale + offset.x,
            y: offset.y - yard.y * scale
        )
    }
}
