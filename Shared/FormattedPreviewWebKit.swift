import AppKit
import WebKit

final class FormattedPreviewWebView: NSView, WKNavigationDelegate {
    let webView: WKWebView
    private var allowedDirectory: URL?

    override init(frame frameRect: NSRect) {
        let configuration = WKWebViewConfiguration()
        configuration.suppressesIncrementalRendering = false
        if #available(macOS 11.3, *) {
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: frameRect)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func load(html: String, baseURL: URL) {
        allowedDirectory = baseURL.hasDirectoryPath ? baseURL : baseURL.deletingLastPathComponent()
        webView.loadHTMLString(html, baseURL: allowedDirectory)
    }

    func reset() {
        allowedDirectory = nil
        webView.loadHTMLString("", baseURL: nil)
    }

  // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.navigationType == .other || navigationAction.navigationType == .linkActivated else {
            decisionHandler(.allow)
            return
        }
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "about" || scheme == "data" {
            decisionHandler(.allow)
            return
        }
        if scheme == "http" || scheme == "https" {
            decisionHandler(.cancel)
            return
        }
        if scheme == "file", let allowedDirectory,
           url.deletingLastPathComponent().standardizedFileURL.path.hasPrefix(
               allowedDirectory.standardizedFileURL.path
           ) {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }
}