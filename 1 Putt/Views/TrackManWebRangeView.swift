import SwiftUI
import WebKit

struct RangeWebShot: Encodable {
    let id: Int
    let carry: String
    let total: String
    let curve: String
    let clubSpeed: String
    let ballSpeed: String
    let smash: String
    let spin: String
    let attack: String
    let path: String
    let faceToPath: String
    let apexYds: Double?
    let offlineFt: Double?
    let cameraAngle: Int
    let timestamp: String
}

struct RangeWebPayload: Encodable {
    let shots: [RangeWebShot]
    let selectedId: Int?
    let tracerColor: String
}

enum RangeWebSessionBuilder {
    static let defaultTracerColor = "#00f0ff"

    static func jsonString(from shots: [ShotData], tracerColor: String) -> String {
        let mapped = shots.enumerated().map { index, shot -> RangeWebShot in
            let number = shots.count - index
            let measured = shot.reportsMeasuredValues
            let apex = measured
                ? shot.apexYards
                : (shot.apexYards ?? max(8, shot.carryYards * 0.22 * tan(shot.launchAngleDeg * .pi / 180.0)))
            // Positive offline is right of target in the web range. Measured shots use only what was sent.
            let offlineYards = measured
                ? shot.offlineYards
                : (shot.offlineYards ?? shot.curveYards ?? shot.carryYards * tan(shot.azimuthDeg * .pi / 180.0))
            let curve: String
            if measured {
                curve = offlineYards.map(offlineLabel) ?? "—"
            } else if shot.curveYards == nil, let offlineYards {
                curve = offlineLabel(offlineYards)
            } else {
                curve = shot.curveLabel
            }
            let smash = shot.smash ?? (measured ? nil : (shot.smashFactor > 0 ? shot.smashFactor : nil))
            return RangeWebShot(
                id: number,
                carry: shot.carryWasProvided ? String(format: "%.1f", shot.carryYards) : "—",
                total: shot.totalYards.map { String(format: "%.1f", $0) }
                    ?? (measured ? "—" : String(format: "%.1f", shot.displayedTotalYards)),
                curve: curve,
                clubSpeed: shot.clubSpeedMph > 0 ? String(format: "%.1f", shot.clubSpeedMph) : "—",
                ballSpeed: shot.ballSpeedMph > 0 ? String(format: "%.1f", shot.ballSpeedMph) : "—",
                smash: smash.map { String(format: "%.2f", $0) } ?? "—",
                spin: shot.spinLabel ?? "—",
                attack: shot.attackAngleDeg.map { String(format: "%.1f", $0) } ?? "—",
                path: shot.clubPathDeg.map { String(format: "%.1f", $0) } ?? "—",
                faceToPath: shot.faceToPathDeg.map { String(format: "%.1f", $0) } ?? "—",
                apexYds: apex,
                offlineFt: offlineYards.map { $0 * 3 },
                cameraAngle: 2,
                timestamp: "Live shot"
            )
        }
        let payload = RangeWebPayload(
            shots: mapped,
            selectedId: mapped.first?.id,
            tracerColor: isHexColor(tracerColor) ? tracerColor : defaultTracerColor
        )
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return ##"{"shots":[],"selectedId":null,"tracerColor":"#00f0ff"}"##
        }
        return json
    }

    /// `#RRGGBB`
    nonisolated static func isHexColor(_ value: String) -> Bool {
        value.count == 7 && value.first == "#" && value.dropFirst().allSatisfy(\.isHexDigit)
    }

    nonisolated private static func offlineLabel(_ yards: Double) -> String {
        if abs(yards) < 0.5 { return "0" }
        return "\(Int(abs(yards).rounded()))\(yards > 0 ? "R" : "L")"
    }
}

struct TrackManWebRangeView: UIViewRepresentable {
    let shots: [ShotData]
    var tracerColor: String = RangeWebSessionBuilder.defaultTracerColor
    var onTracerColorChange: (String) -> Void = { _ in }
    var onBack: () -> Void

    func makeCoordinator() -> TrackManWebCoordinator {
        TrackManWebCoordinator(onBack: onBack, onTracerColorChange: onTracerColorChange)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "pitrax")
        config.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false

        if let url = Bundle.main.url(forResource: "trackman_range", withExtension: "html")
            ?? Bundle.main.url(forResource: "trackman_range", withExtension: "html", subdirectory: "Web") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onBack = onBack
        context.coordinator.onTracerColorChange = onTracerColorChange
        let json = RangeWebSessionBuilder.jsonString(from: shots, tracerColor: tracerColor)
        context.coordinator.pushSession(json, to: webView)
    }
}

final class TrackManWebCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var onBack: () -> Void
    var onTracerColorChange: (String) -> Void
    var isReady = false
    var pendingJSON: String?
    private var lastPushedJSON: String?

    init(onBack: @escaping () -> Void, onTracerColorChange: @escaping (String) -> Void) {
        self.onBack = onBack
        self.onTracerColorChange = onTracerColorChange
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        if let pendingJSON {
            inject(pendingJSON, into: webView)
            self.pendingJSON = nil
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "pitrax" else { return }
        if (message.body as? String) == "back" {
            DispatchQueue.main.async {
                self.onBack()
            }
        } else if let body = message.body as? [String: Any],
                  body["type"] as? String == "tracerColor",
                  let color = (body["color"] as? String)?.lowercased(),
                  RangeWebSessionBuilder.isHexColor(color) {
            DispatchQueue.main.async {
                self.onTracerColorChange(color)
            }
        }
    }

    func pushSession(_ json: String, to webView: WKWebView) {
        guard json != lastPushedJSON else { return }
        lastPushedJSON = json
        if isReady {
            inject(json, into: webView)
        } else {
            pendingJSON = json
        }
    }

    private func inject(_ json: String, into webView: WKWebView) {
        webView.evaluateJavaScript("window.PITRAX && window.PITRAX.setSession(\(json));") { _, _ in }
    }
}
