import SwiftUI

private enum TrackManTheme {
    static let compare = Color(red: 0.92, green: 0.42, blue: 0.16)
}

struct TrackManRangeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var manager = LaunchMonitorManager()
    @EnvironmentObject private var link: LaunchMonitorLink
    @AppStorage("rangeTracerColor") private var tracerColor = RangeWebSessionBuilder.defaultTracerColor
    @State private var showsAlignment = false
    @State private var alignmentDismissed = false

    private var recordedShots: [ShotData] {
        let monitorShots = link.shots.compactMap(\.flightShotData).filter(\.hasRecordedFlight)
        return monitorShots.isEmpty ? manager.shotHistory.filter(\.hasRecordedFlight) : monitorShots
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TrackManWebRangeView(
                shots: recordedShots,
                elevationFeet: link.elevationFeet,
                onElevationChange: { link.elevationFeet = $0 },
                tracerColor: tracerColor,
                onTracerColorChange: { tracerColor = $0 }
            ) {
                dismiss()
            }
            .ignoresSafeArea()

            if showsAlignment && !alignmentDismissed {
                alignmentOverlay
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #if os(iOS)
        .statusBarHidden(true)
        #endif
        .onAppear {
            manager.connect()
            link.start()
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .landscape)
            #endif
            Task {
                try? await Task.sleep(for: .seconds(5))
                guard !alignmentDismissed else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    showsAlignment = true
                }
            }
        }
        .onDisappear {
            manager.disconnect()
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .portrait)
            #endif
        }
    }

    private var alignmentOverlay: some View {
        GeometryReader { geo in
            let cameraHeight = min(190, max(120, geo.size.height - 132))
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 10) {
                    HStack {
                        Button(action: closeAlignment) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                    .font(.caption.weight(.bold))
                                Text("BACK")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Text("CAMERA ALIGNMENT")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Color.clear.frame(width: 72, height: 1)
                    }
                    AlignmentOverlayView(
                        cameraImage: link.cameraImage ?? manager.liveCameraImage,
                        cameraHeight: cameraHeight
                    )
                    Button("Continue to Range", action: closeAlignment)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(TrackManTheme.compare)
                }
                .padding(12)
                .frame(maxWidth: min(520, geo.size.width - 36))
                .background(Color.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 16))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.9), lineWidth: 2)
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .transition(.opacity)
    }

    private func closeAlignment() {
        withAnimation {
            alignmentDismissed = true
            showsAlignment = false
        }
    }
}
