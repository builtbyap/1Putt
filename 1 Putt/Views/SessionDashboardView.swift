import SwiftUI

struct SessionDashboardView: View {
    @State private var manager = LaunchMonitorManager()
    @EnvironmentObject private var link: LaunchMonitorLink

    private var monitorShots: [ShotData] {
        link.shots.compactMap(\.flightShotData)
    }

    private var sessionShots: [ShotData] {
        link.shots.isEmpty ? manager.shotHistory : monitorShots
    }

    private var latestShot: ShotData? {
        link.shots.isEmpty ? manager.latestShot : link.shots.first?.flightShotData
    }

    private func mph(_ value: Double) -> String {
        value > 0 ? String(format: "%.1f mph", value) : "--"
    }

    private func rpm(_ shot: ShotData) -> String {
        shot.spinLabel.map { "\($0) rpm" } ?? "--"
    }

    private func carry(_ shot: ShotData) -> String {
        shot.carryWasProvided ? "\(Int(shot.carryYards.rounded()))" : "---"
    }

    private func launch(_ shot: ShotData) -> String {
        shot.launchWasProvided ? String(format: "%.1f°", shot.launchAngleDeg) : "--"
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    HStack {
                        Circle()
                            .fill(manager.isConnected ? Color.green : Color.red)
                            .frame(width: 12, height: 12)
                        Text(manager.isConnected ? "Live (Fly.io Cloud)" : "Disconnected")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Spacer()
                        Button(manager.isConnected ? "Disconnect" : "Connect") {
                            if manager.isConnected {
                                manager.disconnect()
                            } else {
                                manager.connect()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(manager.isConnected ? .red : .blue)
                    }
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("CAMERA ALIGNMENT")
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)

                        AlignmentOverlayView(host: link.monitorHost)
                    }

                    VStack(spacing: 12) {
                        Text("CARRY YARDS")
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundColor(.secondary)

                        Text(latestShot.map(carry) ?? "---")
                            .font(.system(size: 72, weight: .heavy, design: .rounded))
                            .foregroundColor(.primary)

                        HStack(spacing: 40) {
                            MetricPill(
                                title: "Ball Speed",
                                value: latestShot.map { mph($0.ballSpeedMph) } ?? "--"
                            )
                            MetricPill(
                                title: "Launch Angle",
                                value: latestShot.map(launch) ?? "--"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(Color(.systemBackground))
                    .cornerRadius(20)
                    .shadow(color: Color.black.opacity(0.05), radius: 10, x: 0, y: 5)
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("SHOT TRACER")
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)

                        GolfTrajectoryView(
                            shot: latestShot,
                            isChip: link.shots.isEmpty ? false : (link.shots.first?.isChip ?? false)
                        )
                            .padding(.horizontal)
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 15) {
                        SecondaryCard(
                            title: "Club Speed",
                            value: latestShot.map { mph($0.clubSpeedMph) } ?? "--"
                        )
                        SecondaryCard(
                            title: "Spin Rate",
                            value: latestShot.map(rpm) ?? "--"
                        )
                    }
                    .padding(.horizontal)

                    HStack {
                        Text("Session History")
                            .font(.headline)
                        Spacer()
                        Text("\(sessionShots.count) Shots")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal)

                    ForEach(sessionShots) { shot in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Carry: \(shot.carryWasProvided ? "\(Int(shot.carryYards.rounded())) yds" : "---")")
                                    .fontWeight(.semibold)
                                Text("Speed: \(mph(shot.ballSpeedMph))  |  Launch: \(launch(shot))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(rpm(shot))
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color(.systemBackground))
                        .cornerRadius(12)
                    }
                    .padding(.horizontal)
                }
                .padding(.top)
            }
        }
        .navigationTitle("PiTrax Pro")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.connect()
            link.start()
        }
        .onDisappear {
            manager.disconnect()
        }
    }
}

struct MetricPill: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.headline)
                .fontWeight(.bold)
        }
    }
}

struct SecondaryCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)
            Text(value)
                .font(.title2)
                .fontWeight(.bold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(14)
        .shadow(color: Color.black.opacity(0.03), radius: 5, x: 0, y: 2)
    }
}
