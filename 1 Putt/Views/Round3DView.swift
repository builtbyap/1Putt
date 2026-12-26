import RealityKit
import SwiftUI
import UIKit

/// A round of golf on an imported course, rendered with RealityKit and a virtual camera.
struct Round3DView: View {
    @EnvironmentObject private var link: LaunchMonitorLink
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scene: Round3DScene
    @State private var updates: EventSubscription?
    @State private var lastDrag: CGSize = .zero
    @State private var zoomStart: Float?

    init(course: Course, holes: [Hole]) {
        _scene = StateObject(wrappedValue: Round3DScene(model: Round3DViewModel(course: course, holes: holes)))
    }

    private var model: Round3DViewModel { scene.model }

    var body: some View {
        ZStack {
            RealityView { content in
                content.camera = .virtual
                if let environment = scene.environment {
                    content.environment = .skybox(environment)
                }
                content.add(scene.root)
                updates = content.subscribe(to: SceneEvents.Update.self) { event in
                    scene.update(deltaTime: event.deltaTime)
                }
            }
            .ignoresSafeArea()
            .gesture(drag)
            .simultaneousGesture(pinch)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { scene.viewSize = $0 }

            Round3DHUD(
                model: model,
                tuftCount: scene.tuftCount,
                showsPaintMap: scene.showsPaintMap,
                togglePaintMap: { scene.showsPaintMap.toggle() }
            ) { dismiss() }
        }
        .background(Color(red: 0.45, green: 0.68, blue: 0.92))
        .statusBarHidden()
        .onAppear {
            link.start()
            model.start()
            // Shots arrive without the screen being touched, so keep it awake.
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.stop()
            updates?.cancel()
        }
        .onReceive(link.liveShots) { shot in
            model.receive(shot)
        }
    }

    /// Turns the aim, or slides the hole view.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let step = CGSize(
                    width: value.translation.width - lastDrag.width,
                    height: value.translation.height - lastDrag.height
                )
                lastDrag = value.translation
                if model.showsHoleView {
                    scene.panHoleView(by: step)
                } else {
                    model.rotateAim(by: step.width * 0.0025)
                }
            }
            .onEnded { _ in lastDrag = .zero }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard model.showsHoleView else { return }
                let start = zoomStart ?? scene.zoom
                zoomStart = start
                scene.zoomHoleView(to: start * Float(value.magnification))
            }
            .onEnded { _ in zoomStart = nil }
    }
}
