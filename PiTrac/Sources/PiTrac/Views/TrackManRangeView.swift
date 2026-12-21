import SwiftUI

private enum TrackManTheme {
    static let compare = Color(red: 0.92, green: 0.42, blue: 0.16)
}

private enum RangePage: Hashable {
    case range
    case alignment
}

struct TrackManRangeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var manager = LaunchMonitorManager()
    @State private var page: RangePage = .range
    @State private var alignmentDismissed = false

    private var recordedShots: [ShotData] {
        manager.shotHistory.filter(\.hasRecordedFlight)
    }

    var body: some View {
        VStack(spacing: 0) {
            rangeTabs
            ZStack {
                TrackManWebRangeView(shots: recordedShots) {
                    dismiss()
                }
                .opacity(page == .range ? 1 : 0)
                .allowsHitTesting(page == .range)

                if page == .alignment {
                    alignmentPage
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .trackManChrome()
        .onAppear {
            manager.connect()
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .landscape)
            #endif
            Task {
                try? await Task.sleep(for: .seconds(5))
                guard !alignmentDismissed else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    page = .alignment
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

    private var rangeTabs: some View {
        HStack(spacing: 8) {
            rangeTab("RANGE", page: .range)
            rangeTab("ALIGNMENT", page: .alignment)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black)
    }

    private func rangeTab(_ title: String, page tab: RangePage) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                page = tab
            }
        } label: {
            Text(title)
                .font(.caption.weight(.bold))
                .tracking(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .foregroundStyle(page == tab ? .black : .white.opacity(0.7))
                .background(page == tab ? TrackManTheme.compare : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var alignmentPage: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    closeAlignment()
                } label: {
                    Label("BACK", systemImage: "chevron.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.plain)
                Spacer()
                Text("CAMERA ALIGNMENT")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Color.clear.frame(width: 72, height: 1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            AlignmentOverlayView(cameraImage: manager.liveCameraImage, cameraHeight: 220)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private func closeAlignment() {
        alignmentDismissed = true
        withAnimation(.easeInOut(duration: 0.25)) {
            page = .range
        }
    }
}

extension View {
    @ViewBuilder
    func trackManChrome() -> some View {
        #if os(iOS)
        self
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #else
        self
        #endif
    }
}
