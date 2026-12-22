import SwiftUI
import WebKit

/// Live alignment page from the launch monitor: http://<host>:5151/
/// The shot WebSocket stays on its own connection; this view only loads the camera page.
struct AlignmentCameraFeed: View {
    var host: String?
    var height: CGFloat

    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var failed = false
    @State private var reloadToken = 0
    @State private var useLocalName = false

    private var pageURL: URL? {
        let raw = useLocalName ? "linux.local" : (host?.isEmpty == false ? host! : "linux.local")
        var components = URLComponents()
        components.scheme = "http"
        components.host = Self.cameraHost(raw)
        components.port = 5151
        components.path = "/"
        return components.url
    }

    /// Drops an interface suffix such as `%en0`, which the shot connection can include.
    private static func cameraHost(_ host: String) -> String {
        var name = host
        if name.hasPrefix("["), let end = name.firstIndex(of: "]") {
            name = String(name[name.index(after: name.startIndex)..<end])
        }
        if let zone = name.firstIndex(of: "%") {
            name = String(name[..<zone])
        }
        return name
    }

    private var shouldRun: Bool {
        visible && scenePhase == .active
    }

    var body: some View {
        ZStack {
            Color.black
            AlignmentWebView(
                url: pageURL,
                reloadToken: reloadToken,
                active: shouldRun,
                onSuccess: { failed = false },
                onFailure: {
                    failed = true
                    // An IP can still be blocked by App Transport Security; the local name is allowed.
                    if !useLocalName, host != nil {
                        useLocalName = true
                        reloadToken += 1
                    }
                }
            )
            if failed {
                VStack(spacing: 10) {
                    Text("Can't reach the launch monitor")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Button("Retry") {
                        failed = false
                        reloadToken += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding()
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(Color.black)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: shouldRun && failed) {
            guard shouldRun, failed else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, shouldRun, failed else { return }
                reloadToken += 1
            }
        }
    }
}

private struct AlignmentWebView: UIViewRepresentable {
    var url: URL?
    var reloadToken: Int
    var active: Bool
    var onSuccess: () -> Void
    var onFailure: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSuccess: onSuccess, onFailure: onFailure)
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.bouncesZoom = false
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onSuccess = onSuccess
        context.coordinator.onFailure = onFailure
        context.coordinator.apply(url: url, reloadToken: reloadToken, active: active, to: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop(webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onSuccess: () -> Void
        var onFailure: () -> Void
        private var loadedToken: Int?
        private var loadedURL: URL?
        private var running = false

        init(onSuccess: @escaping () -> Void, onFailure: @escaping () -> Void) {
            self.onSuccess = onSuccess
            self.onFailure = onFailure
        }

        func apply(url: URL?, reloadToken: Int, active: Bool, to webView: WKWebView) {
            guard active, let url else {
                if running { stop(webView) }
                return
            }
            running = true
            guard loadedToken != reloadToken || loadedURL != url else { return }
            loadedToken = reloadToken
            loadedURL = url
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8))
        }

        func stop(_ webView: WKWebView) {
            running = false
            loadedToken = nil
            loadedURL = nil
            webView.stopLoading()
            webView.evaluateJavaScript("window.__alignmentPoll = false;", completionHandler: nil)
            webView.loadHTMLString("", baseURL: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard running else { return }
            // iOS WebKit does not paint a multipart MJPEG stream inside an image,
            // so the monitor's page loads but the picture stays black. Keep that
            // page, including its target line and status text, and refresh the
            // picture from the monitor's still image instead.
            webView.evaluateJavaScript(Self.stillFrameScript, completionHandler: nil)
            onSuccess()
        }

        /// Replaces the page's MJPEG image with about 10 still frames a second.
        private static let stillFrameScript = """
        (function () {
          if (window.__alignmentPoll) return;
          var img = document.getElementById('v') || document.querySelector('img');
          if (!img) return;
          window.__alignmentPoll = true;
          function next() {
            if (!window.__alignmentPoll) return;
            img.onload = function () { setTimeout(next, 40); };
            img.onerror = function () { setTimeout(next, 300); };
            img.src = '/camera.jpg?t=' + Date.now();
          }
          next();
        })();
        """

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportFailure(error)
        }

        private func reportFailure(_ error: Error) {
            let cancelled = (error as NSError).code == NSURLErrorCancelled
            guard running, !cancelled else { return }
            onFailure()
        }
    }
}
