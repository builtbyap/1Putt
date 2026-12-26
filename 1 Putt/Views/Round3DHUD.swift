import SwiftUI

/// Everything drawn over the 3D round: score, shot numbers, minimap, controls and cards.
struct Round3DHUD: View {
    @EnvironmentObject private var link: LaunchMonitorLink
    @ObservedObject var model: Round3DViewModel
    var tuftCount = 0
    var showsPaintMap = false
    var togglePaintMap: () -> Void = {}
    let close: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            topBar
            HStack(alignment: .top) {
                monitorStatus
                Spacer()
            }
            if let report = model.report {
                ShotReportCard(report: report)
                    .transition(.opacity)
            } else if let message = model.message {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity)
            } else if model.phase == .address, model.fairwayTarget != nil {
                Text("Aim down the fairway. Best shot: the green, then the pin.")
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            Spacer()
            bottomBar
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.4), value: model.report)
        .animation(.easeInOut(duration: 0.4), value: model.message)
        .overlay { card }
        .autoChipping(yards: model.yardsToPlay)
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(spacing: 14) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Leave round")
            VStack(alignment: .leading, spacing: 0) {
                Text("Hole \(model.hole.number)").font(.headline)
                Text(model.hole.par > 0 ? "Par \(model.hole.par)" : "Par –")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            stat("\(Int(model.yardsToPin.rounded()))", "yd to pin")
            stat("\(model.score.strokes)", model.score.strokes == 1 ? "stroke" : "strokes")
            stat(HoleScore.label(versusPar: model.roundVersusPar), "round")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var monitorStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(link.connected ? "Connected" : "Searching…")
            } icon: {
                Circle()
                    .fill(link.connected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
            }
            .font(.caption.weight(.semibold))
            ChippingToggle()
                .font(.caption)
                .controlSize(.mini)
                .fixedSize()
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                #if DEBUG
                Button("Simulate Shot") { link.simulateShot(yards: model.yardsToPin) }
                    .buttonStyle(HUDButtonStyle())
                    .disabled(model.phase != .address)
                Text("Tufts \(tuftCount)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .accessibilityLabel("Tuft count \(tuftCount)")
                Button(showsPaintMap ? "Hide paint map" : "Paint map") { togglePaintMap() }
                    .buttonStyle(HUDButtonStyle())
                    .accessibilityLabel(showsPaintMap ? "Hide paint map" : "Show paint map")
                #endif
                Button(model.showsHoleView ? "Back to ball" : "Hole view") {
                    model.showsHoleView.toggle()
                }
                .buttonStyle(HUDButtonStyle())
                .disabled(model.phase != .address)
                Text(model.course.hasCanopyTrees == true ? "© OpenStreetMap contributors\n\(CanopyHeight.attribution)" : "© OpenStreetMap contributors")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
            }
            Spacer()
            HoleCanvas(hole: model.hole, ball: model.ballYards, lastShotPath: model.lastShotYards, padding: 24, fitsRough: false)
                .frame(width: 96, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.6)))
                .accessibilityLabel("Hole map")
        }
    }

    // MARK: - Cards

    @ViewBuilder
    private var card: some View {
        switch model.phase {
        case .intro:
            VStack(spacing: 6) {
                Text(model.course.name).font(.subheadline).foregroundStyle(.secondary)
                Text("Hole \(model.hole.number)").font(.largeTitle.bold())
                Text(introLine).font(.headline)
                Button("Play") { model.beginPlay() }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.red)
                    .padding(.top, 6)
            }
            .multilineTextAlignment(.center)
            .modifier(CardBackground())
        case .holeSummary:
            VStack(spacing: 10) {
                Text("Hole \(model.hole.number)").font(.title2.bold())
                HStack(spacing: 24) {
                    stat("\(model.score.strokes)", model.score.strokes == 1 ? "stroke" : "strokes")
                    stat("\(model.score.putts)", model.score.putts == 1 ? "putt" : "putts")
                    stat(HoleScore.label(versusPar: model.score.versusPar), "vs par")
                }
                if model.score.penalties > 0 {
                    Text("Includes \(model.score.penalties) penalty").font(.caption).foregroundStyle(.secondary)
                }
                Button(summaryButton) {
                    if model.holes.count == 1 { close() } else { model.nextHole() }
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.red)
            }
            .modifier(CardBackground())
        case .scorecard:
            scorecard.modifier(CardBackground())
        case .address, .flying, .result:
            EmptyView()
        }
    }

    private var introLine: String {
        let yards = "\(Int(model.yardsToPin.rounded())) yards"
        return model.hole.par > 0 ? "Par \(model.hole.par) · \(yards)" : yards
    }

    private var summaryButton: String {
        if model.holes.count == 1 { return "Done" }
        return model.isLastHole ? "See scorecard" : "Next hole"
    }

    private var scorecard: some View {
        VStack(spacing: 10) {
            Text("Scorecard").font(.title2.bold())
            ScrollView {
                Grid(horizontalSpacing: 22, verticalSpacing: 6) {
                    GridRow {
                        Text("Hole"); Text("Par"); Text("Strokes"); Text("Putts"); Text("+/–")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    ForEach(model.scores) { score in
                        GridRow {
                            Text("\(score.number)")
                            Text(score.par > 0 ? "\(score.par)" : "–")
                            Text("\(score.strokes)")
                            Text("\(score.putts)")
                            Text(HoleScore.label(versusPar: score.versusPar))
                        }
                    }
                    Divider()
                    GridRow {
                        Text("Total")
                        Text("\(model.scores.map(\.par).reduce(0, +))")
                        Text("\(model.scores.map(\.strokes).reduce(0, +))")
                        Text("\(model.scores.map(\.putts).reduce(0, +))")
                        Text(HoleScore.label(versusPar: model.roundVersusPar))
                    }
                    .bold()
                }
                .monospacedDigit()
            }
            .frame(maxHeight: 460)
            .scrollBounceBehavior(.basedOnSize)
            Button("Done", action: close)
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.red)
        }
    }
}

private struct ShotReportCard: View {
    let report: Round3DViewModel.ShotReport

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                value(String(format: "%.0f yd", report.carryYards), "carry")
                value(String(format: "%.0f yd", report.totalYards), "total")
                value(String(format: "%.0f mph", report.ballMph), "ball")
                value(String(format: "%.1f°", report.launchDeg), "launch")
                value(direction, "direction")
                value(report.lie.title, "lie")
            }
            if let note = report.note {
                Text(note).font(.footnote.weight(.semibold))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var direction: String {
        String(format: "%.1f°", abs(report.directionDeg)) + (report.directionDeg >= 0 ? " R" : " L")
    }

    private func value(_ text: String, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text(text).font(.subheadline.weight(.semibold).monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct HUDButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

private struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(24)
    }
}
