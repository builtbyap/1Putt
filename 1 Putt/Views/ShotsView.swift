import SwiftUI

struct ShotsView: View {
    @EnvironmentObject private var link: LaunchMonitorLink

    var body: some View {
        NavigationStack {
            List(link.shots) { shot in
                HStack {
                    Text("Shot \(shot.shot)")
                        .fontWeight(.semibold)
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
