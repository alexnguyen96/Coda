import Flutter
import UIKit
import WebKit

/// The web player of a music service, which plays its songs by itself in this
/// app. It stands behind the app's own view, where nobody sees it; a platform
/// view shows it for as long as the listener signs in on it.
final class PlayerPagePlugin: NSObject, FlutterPlatformViewFactory {
    static let channelName = "com.zarz.mornye/player_page"
    static let viewType = "\(channelName)/view"

    private let channel: FlutterMethodChannel
    private let window: () -> UIWindow?
    private var page: PlayerPage?

    /// Whose sign-in the open page has.
    private var account = ""

    /// The view that shows the page now.
    private weak var frame: PageFrame?

    init(messenger: FlutterBinaryMessenger, window: @escaping () -> UIWindow?) {
        self.window = window
        channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result)
        }
    }

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        switch call.method {
        case "open":
            let given = call.arguments as? [String: Any] ?? [:]
            guard let address = (given["address"] as? String).flatMap(URL.init(string:)) else {
                result(FlutterError(code: "failed", message: "Not an address", details: nil))
                return
            }
            account = given["account"] as? String ?? ""
            open(
                address,
                blocked: given["blocked"] as? [String] ?? [],
                script: given["script"] as? String ?? "",
                sites: given["sites"] as? [String] ?? []
            )
            result(nil)
        case "close":
            close()
            result(nil)
        case "mute":
            // A web view here cannot be told to; the script in the page can.
            result(false)
        case "run":
            guard let page, let script = call.arguments as? String else {
                result(FlutterError(code: "closed", message: "No page is open", details: nil))
                return
            }
            page.web.evaluateJavaScript(script) { value, _ in result(value as? String) }
        case "hasCookie":
            let given = call.arguments as? [String: String] ?? [:]
            let host = given["site"].flatMap(URL.init(string:))?.host ?? ""
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                result(cookies.contains { $0.name == given["name"] && !$0.value.isEmpty && goes($0, to: host) })
            }
        case "cookies":
            // What the page itself would send to the site.
            let given = call.arguments as? [String: String] ?? [:]
            let host = given["site"].flatMap(URL.init(string:))?.host ?? ""
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                let sent = cookies.filter { $0.path == "/" && goes($0, to: host) }
                result(sent.isEmpty ? nil : sent.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
            }
        case "forget":
            let given = call.arguments as? [String: Any] ?? [:]
            let hosts = given["sites"] as? [String] ?? []
            // All pages keep what they know in one place, by website.
            let store = WKWebsiteDataStore.default(), types = WKWebsiteDataStore.allWebsiteDataTypes()
            if given["account"] as? String == account { close() }
            store.fetchDataRecords(ofTypes: types) { records in
                let known = records.filter { record in
                    hosts.contains { $0 == record.displayName || $0.hasSuffix(".\(record.displayName)") }
                }
                store.removeData(ofTypes: types, for: known) { result(nil) }
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func open(_ address: URL, blocked: [String], script: String, sites: [String]) {
        let page = self.page ?? PlayerPage { [weak self] event, about in
            if event == "gone" { self?.close() }
            self?.channel.invokeMethod(event, arguments: about)
        }
        self.page = page
        if let frame { page.show(in: frame) } else { page.hide(in: window()) }
        page.follow(blocked: blocked, script: script, sites: sites) { [weak page] in
            page?.web.load(URLRequest(url: address))
        }
    }

    private func close() {
        page?.web.stopLoading()
        page?.web.removeFromSuperview()
        page = nil
    }

    // The view that shows it

    func create(withFrame rect: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        let frame = PageFrame(frame: rect)
        frame.left = { [weak self, weak frame] in
            // It can have moved on to another view.
            guard let self, self.frame == nil || self.frame === frame else { return }
            self.frame = nil
            self.page?.hide(in: self.window())
        }
        self.frame = frame
        page?.show(in: frame)
        return PageView(frame)
    }
}

/// Holds the page while it is shown.
private final class PageFrame: UIView {
    var left: (() -> Void)?
}

private final class PageView: NSObject, FlutterPlatformView {
    private let frame: PageFrame

    init(_ frame: PageFrame) {
        self.frame = frame
    }

    deinit {
        let left = frame.left
        DispatchQueue.main.async { left?() }
    }

    func view() -> UIView { frame }
}

private final class PlayerPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    private let tell: (String, String?) -> Void
    private var following: NSKeyValueObservation?

    init(tell: @escaping (String, String?) -> Void) {
        self.tell = tell
        let configuration = WKWebViewConfiguration()
        // To a phone the services only offer their app.
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        configuration.allowsInlineMediaPlayback = true
        // The song starts because the listener chose it outside the page.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        following = web.observe(\.url, options: [.new]) { [weak self] web, _ in
            guard let address = web.url?.absoluteString else { return }
            self?.tell("address", address)
        }
    }

    /// Takes what the page may not load, and the `script` that runs on its
    /// `sites` before their own. Calls `ready` once a page may load with it.
    func follow(blocked: [String], script: String, sites: [String], ready: @escaping () -> Void) {
        let content = web.configuration.userContentController
        content.removeAllUserScripts()
        if !script.isEmpty, let list = try? JSONEncoder().encode(sites) {
            let places = String(decoding: list, as: UTF8.self)
            content.addUserScript(WKUserScript(
                source: "if (\(places).includes(location.origin)) {\n\(script)\n}",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        guard !blocked.isEmpty, let rules = blockingRules(blocked) else {
            content.removeAllContentRuleLists()
            ready()
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "PlayerPage",
            encodedContentRuleList: rules
        ) { list, _ in
            content.removeAllContentRuleLists()
            if let list { content.add(list) }
            ready()
        }
    }

    func show(in frame: UIView) {
        web.removeFromSuperview()
        web.isUserInteractionEnabled = true
        web.accessibilityElementsHidden = false
        web.frame = frame.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        frame.addSubview(web)
    }

    /// A page in no window stops. This one lies behind everything else.
    func hide(in window: UIWindow?) {
        web.removeFromSuperview()
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        web.autoresizingMask = []
        web.frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        window?.insertSubview(web, at: 0)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        let main = navigationAction.targetFrame?.isMainFrame ?? true
        decisionHandler(scheme == "https" || !main && scheme == "about" ? .allow : .cancel)
    }

    /// A new window opens in this one.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Another page took its place.
        let replaced = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if !replaced { tell("failed", error.localizedDescription) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        tell("gone", nil)
    }
}

/// The `rules` as WebKit takes them. A rule is a host with all below it, and
/// what the path starts with where it names one: `example.com/ads/`.
private func blockingRules(_ rules: [String]) -> String? {
    let list = rules.map { rule -> [String: Any] in
        let whole = rule.contains("/") ? rule : rule + "[:/]"
        let pattern = "^https?://([^/]*\\.)?" + whole.replacingOccurrences(of: ".", with: "\\.")
        return ["trigger": ["url-filter": pattern], "action": ["type": "block"]]
    }
    return (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) }
}

/// Whether the `cookie` still counts and is one that `host` gets. One whose
/// domain begins with a dot is for the hosts below it as well.
private func goes(_ cookie: HTTPCookie, to host: String) -> Bool {
    guard (cookie.expiresDate ?? .distantFuture) > Date() else { return false }
    return host == cookie.domain || cookie.domain.hasPrefix(".") && ".\(host)".hasSuffix(cookie.domain)
}
