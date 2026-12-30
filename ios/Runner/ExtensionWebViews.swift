import Flutter
import UIKit
import WebKit

/// The web views extensions get: a locked one for the page an extension
/// brings along, and one to sign in on a website. Each keeps its cookies and
/// storage to itself, for as long as it is open.
final class ExtensionWebViewFactory: NSObject, FlutterPlatformViewFactory {
    static let viewType = "com.zarz.mornye/extension_web"

    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        ExtensionWebView(
            frame: frame,
            channel: FlutterMethodChannel(name: "\(Self.viewType)/\(viewId)", binaryMessenger: messenger),
            callback: (args as? [String: Any])?["callback"] as? String
        )
    }
}

/// With a `callback` it signs in on a website and ends at that address;
/// without one it shows a page Dart gives it, which can go nowhere. What the
/// page may load is up to the policy in its head.
private final class ExtensionWebView: NSObject, FlutterPlatformView, WKNavigationDelegate, WKUIDelegate {
    private let web: WKWebView
    private let channel: FlutterMethodChannel
    private let callback: String?

    init(frame: CGRect, channel: FlutterMethodChannel, callback: String?) {
        self.channel = channel
        self.callback = callback
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if callback == nil {
            configuration.userContentController.add(MessageRelay(channel: channel), name: "codaPage")
        }
        web = WKWebView(frame: frame, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        if callback == nil {
            web.isOpaque = false
            web.backgroundColor = .clear
            web.scrollView.backgroundColor = .clear
        }
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result)
        }
    }

    deinit {
        channel.setMethodCallHandler(nil)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "codaPage")
    }

    func view() -> UIView { web }

    private func handle(_ call: FlutterMethodCall, _ result: FlutterResult) {
        let text = call.arguments as? String ?? ""
        switch call.method {
        case "show":
            web.loadHTMLString(text, baseURL: nil)
        case "open":
            guard let address = URL(string: text) else {
                result(FlutterError(code: "failed", message: "Not an address", details: nil))
                return
            }
            web.load(URLRequest(url: address))
        case "tell":
            // The argument is JSON, which is a value in the page's language too.
            web.evaluateJavaScript("CodaPage.receive(\(text))", completionHandler: nil)
        default:
            result(FlutterMethodNotImplemented)
            return
        }
        result(nil)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let address = navigationAction.request.url?.absoluteString ?? ""
        guard let callback else {
            // Only the page itself, which has no address.
            decisionHandler(address == "about:blank" ? .allow : .cancel)
            return
        }
        if isCallback(address, callback) {
            decisionHandler(.cancel)
            channel.invokeMethod("callback", arguments: address)
            return
        }
        let main = navigationAction.targetFrame?.isMainFrame ?? true
        let allowed = address.lowercased().hasPrefix("https://") || (!main && address.hasPrefix("about:"))
        decisionHandler(allowed ? .allow : .cancel)
        if allowed && main { channel.invokeMethod("address", arguments: address) }
    }

    /// A new window opens in this one.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if callback != nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Another page took its place, or the callback ended it.
        let replaced = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if callback != nil && !replaced { channel.invokeMethod("failed", arguments: error.localizedDescription) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        channel.invokeMethod("failed", arguments: nil)
    }
}

/// The web view keeps its message handlers alive, so this one knows nothing
/// of the view.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    private let channel: FlutterMethodChannel

    init(channel: FlutterMethodChannel) {
        self.channel = channel
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String else { return }
        channel.invokeMethod("message", arguments: text)
    }
}

/// Whether `address` is `callback`, whatever is asked or noted after it.
private func isCallback(_ address: String, _ callback: String) -> Bool {
    func place(_ value: String) -> String {
        var plain = value.prefix { $0 != "#" && $0 != "?" }
        while plain.hasSuffix("/") { plain = plain.dropLast() }
        guard let scheme = plain.range(of: "://") else { return plain.lowercased() }
        let path = plain[scheme.upperBound...].firstIndex(of: "/") ?? plain.endIndex
        return plain[..<path].lowercased() + plain[path...]
    }
    return place(address) == place(callback)
}
