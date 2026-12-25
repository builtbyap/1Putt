import SwiftUI

/// Shows and sets the monitor's chipping mode. Used by the shot list and the 3D round.
struct ChippingToggle: View {
    @EnvironmentObject private var link: LaunchMonitorLink

    var body: some View {
        Toggle("Chipping", isOn: Binding(
            get: { link.chipMode },
            set: { link.setChipMode($0) }
        ))
        .disabled(!link.connected)
    }
}

struct ShotsView: View {
    @EnvironmentObject private var link: LaunchMonitorLink

    var body: some View {
        NavigationStack {
            List(link.shots) { shot in
                HStack {
                    Text("Shot \(shot.shot)")
                        .fontWeight(.semibold)
                    if shot.isChip {
                        Text("Chip")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(ballSpeed(shot))
                        Text("Launch \(launch(shot))  ·  \(direction(shot))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(link.connected ? "Connected" : "Searching…")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ChippingToggle()
                }
            }
        }
        .onAppear {
            link.start()
        }
    }

    private func ballSpeed(_ shot: LaunchMonitorLink.Shot) -> String {
        guard let mph = shot.ball_mph else { return "—" }
        return String(format: "%.1f mph", mph)
    }

    private func launch(_ shot: LaunchMonitorLink.Shot) -> String {
        guard let degrees = shot.launch_deg else { return "—" }
        return String(format: "%.1f°", degrees)
    }

    private func direction(_ shot: LaunchMonitorLink.Shot) -> String {
        guard let degrees = shot.direction_deg else { return "—" }
        return String(format: "%.1f", abs(degrees)) + (degrees >= 0 ? "R" : "L")
    }
}
