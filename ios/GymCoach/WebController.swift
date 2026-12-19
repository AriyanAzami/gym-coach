import Observation
import SwiftUI
import UIKit
import WebKit

enum LinkPolicy: Equatable {
    case allow
    case loadInPlace
    case openExternally

    private static let inlineSchemes: Set<String> = ["about", "blob", "data", "javascript"]

    /// `targetIsMainFrame` is nil when the link asks for a new window.
    static func decide(url: URL, appURL: URL, targetIsMainFrame: Bool?) -> LinkPolicy {
        let scheme = url.scheme?.lowercased() ?? ""
        if inlineSchemes.contains(scheme) { return .allow }
        guard scheme == "http" || scheme == "https" else { return .openExternally }

        let sameHost = url.host()?.lowercased() == appURL.host()?.lowercased()
        switch targetIsMainFrame {
        case nil: return sameHost ? .loadInPlace : .openExternally
        case true?: return sameHost ? .allow : .openExternally
        case false?: return .allow
        }
    }
}

@MainActor
@Observable
final class WebController {
    /// CSS injected into the web app so the native tab bar is the only navigation
    /// chrome inside the web tabs, without modifying `app/`.
    nonisolated static let hideNavCSS = """
    #tabbar, .tabbar { display: none !important; }
    body { --bar-bottom: env(safe-area-inset-bottom) !important; }
    """

    nonisolated static var hideNavScript: String {
        let escaped = hideNavCSS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
        return """
        (function () {
          if (document.getElementById('native-hide-nav')) return;
          var style = document.createElement('style');
          style.id = 'native-hide-nav';
          style.textContent = `\(escaped)`;
          (document.head || document.documentElement).appendChild(style);
        })();
        """
    }

    let webView: WKWebView
    private(set) var loadError: String? = nil

    private let appURL: URL
    @ObservationIgnored private var lastURL: URL
    private let navigator: WebNavigator
    @ObservationIgnored private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    init(appURL: URL) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.hideNavScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        let navigator = WebNavigator()
        webView.navigationDelegate = navigator
        let refresh = UIRefreshControl()
        refresh.addTarget(navigator, action: #selector(WebNavigator.pullToRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        self.webView = webView
        self.navigator = navigator
        self.appURL = appURL
        lastURL = appURL
        navigator.controller = self
        webView.load(URLRequest(url: appURL))
    }

    func load(_ url: URL) {
        loadError = nil
        lastURL = url
        webView.load(URLRequest(url: url))
    }

    /// After a failed load the web view still shows the last page that worked,
    /// so retrying means requesting the failed URL again, not reloading.
    func reload() {
        if loadError != nil || webView.url == nil {
            load(lastURL)
        } else {
            webView.reload()
        }
    }

    /// The web app has no routes, so a section is reached by pressing its nav
    /// button, as the person would.
    func show(_ section: WebSection) {
        let script = "(document.querySelector('.tab[data-tab=\"\(section.rawValue)\"]')?.click(), null)"
        Task { _ = try? await evaluateString(script) }
    }

    func decidePolicy(for url: URL, targetIsMainFrame: Bool?) -> LinkPolicy {
        LinkPolicy.decide(url: url, appURL: appURL, targetIsMainFrame: targetIsMainFrame)
    }

    func openExternally(_ url: URL) {
        UIApplication.shared.open(url)
    }

    fileprivate func didFinish() {
        loadError = nil
        if let url = webView.url { lastURL = url }
        endLoading()
    }

    /// A cancelled navigation is usually replaced by another one, so waiters
    /// keep waiting for that one; only if nothing is loading any more are they
    /// released, or they would wait forever.
    fileprivate func didFail(_ error: any Error) {
        let error = error as NSError
        if Self.isCancellation(error) {
            if !webView.isLoading { endLoading() }
            return
        }
        endLoading()
        loadError = error.localizedDescription
    }

    private static func isCancellation(_ error: NSError) -> Bool {
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return true }
        // 102 is WebKit's "frame load interrupted", raised when a navigation is cancelled by policy.
        return error.domain == "WebKitErrorDomain" && error.code == 102
    }

    private func endLoading() {
        webView.scrollView.refreshControl?.endRefreshing()
        let waiters = loadWaiters
        loadWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func waitForLoad() async {
        await withCheckedContinuation { loadWaiters.append($0) }
    }
}

extension WebController: WebSessionHost {
    func evaluateString(_ expression: String) async throws -> String? {
        if webView.isLoading { await waitForLoad() }
        let value = try await webView.callAsyncJavaScript("return \(expression);", contentWorld: .page)
        return value as? String
    }
}

@MainActor
private final class WebNavigator: NSObject, WKNavigationDelegate {
    weak var controller: WebController?

    @objc func pullToRefresh(_ sender: UIRefreshControl) {
        controller?.reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, let controller else { return .allow }
        switch controller.decidePolicy(for: url, targetIsMainFrame: navigationAction.targetFrame?.isMainFrame) {
        case .allow:
            return .allow
        case .loadInPlace:
            controller.load(url)
            return .cancel
        case .openExternally:
            controller.openExternally(url)
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        controller?.didFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        controller?.didFail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        controller?.didFail(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.reload()
    }
}

/// Each web tab has its own host, and the one web view moves into whichever host
/// is on screen, so the web app keeps its state across tabs.
struct WebView: UIViewRepresentable {
    let controller: WebController

    func makeUIView(context: Context) -> WebHostView {
        WebHostView(webView: controller.webView)
    }

    func updateUIView(_ uiView: WebHostView, context: Context) {
        uiView.adopt()
    }
}

/// Keeps the shared web view attached to the window while a native tab (Today or
/// Log) is on screen, so WebKit keeps its page and session state alive.
struct WebParkingView: UIViewRepresentable {
    let controller: WebController
    let active: Bool

    func makeUIView(context: Context) -> WebHostView {
        WebHostView(webView: controller.webView, adoptsWhenInWindow: active)
    }

    func updateUIView(_ uiView: WebHostView, context: Context) {
        uiView.adoptsWhenInWindow = active
        if active { uiView.adopt() }
    }
}

final class WebHostView: UIView {
    private let webView: WKWebView
    var adoptsWhenInWindow: Bool

    init(webView: WKWebView, adoptsWhenInWindow: Bool = true) {
        self.webView = webView
        self.adoptsWhenInWindow = adoptsWhenInWindow
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if adoptsWhenInWindow { adopt() }
    }

    func adopt() {
        guard adoptsWhenInWindow, window != nil, webView.superview !== self else { return }
        webView.removeFromSuperview()
        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(webView)
    }
}
