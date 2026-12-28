import CryptoKit
import SwiftUI
import WebKit

struct WebView: NSViewRepresentable, Equatable {
    let markdown: String
    let baseDirectory: URL?
    /// Tests use one that takes notes from the first moment on.
    var newCoordinator: () -> Coordinator = { Coordinator() }
    var recovery: PageRecovery?

    /// SwiftUI skips an update that compares equal, and strings do even if they spell é differently.
    static func == (old: WebView, new: WebView) -> Bool {
        old.markdown.hasSameScalars(as: new.markdown) && old.baseDirectory == new.baseDirectory
    }

    func makeCoordinator() -> Coordinator { newCoordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let userContent = WKUserContentController()
        userContent.add(context.coordinator, name: "ready")
        config.userContentController = userContent
        let folder = baseDirectory ?? Bundle.main.bundleURL
        let images = LocalImages(folder: folder)
        config.setURLSchemeHandler(images, forURLScheme: LocalImages.scheme)
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = PageView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.images = images
        context.coordinator.recovery = recovery
        recovery?.use(context.coordinator, in: baseDirectory)

        context.coordinator.loadTemplate(for: folder)
        return webView
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) { coordinator.retire() }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.pendingMarkdown = markdown
        if context.coordinator.bridgeReady {
            context.coordinator.flush()
        }
    }

    private static let renderedTemplate: String = {
        let bundle = Bundle(for: Coordinator.self)
        guard let folder = bundle.url(forResource: "Resources", withExtension: nil),
              let templateData = try? Data(contentsOf: folder.appendingPathComponent("template.html")),
              var html = String(data: templateData, encoding: .utf8)
        else { return "<html><body>Failed to load template.</body></html>" }

        func read(_ name: String) -> String {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }

        let scripts = ["markdown-it.min.js", "markdown-it-task-lists.min.js",
                       "markdown-it-anchor.min.js", "highlight.min.js",
                       "mermaid.min.js", "bridge.js"]
        var hashes: [String] = []
        for s in scripts {
            let script = inlineScript(read(s))
            hashes.append(script.hash)
            html = html.replacingOccurrences(
                of: "<script src=\"\(s)\"></script>",
                with: script.element
            )
        }
        html = html.replacingOccurrences(of: "__SCRIPT_HASHES__", with: hashes.joined(separator: " "))

        html = html.replacingOccurrences(
            of: "<link rel=\"stylesheet\" href=\"github-markdown.css\">",
            with: "<style>\n\(read("github-markdown.css"))\n</style>"
        )
        html = html.replacingOccurrences(
            of: "<link rel=\"stylesheet\" href=\"highlight-github.css\" media=\"(prefers-color-scheme: light)\">",
            with: "<style media=\"(prefers-color-scheme: light)\">\n\(read("highlight-github.css"))\n</style>"
        )
        html = html.replacingOccurrences(
            of: "<link rel=\"stylesheet\" href=\"highlight-github-dark.css\" media=\"(prefers-color-scheme: dark)\">",
            with: "<style media=\"(prefers-color-scheme: dark)\">\n\(read("highlight-github-dark.css"))\n</style>"
        )
        return html
    }()

    /// The element for a bundled script, and the hash that allows it in the content security policy.
    static func inlineScript(_ source: String) -> (element: String, hash: String) {
        // The HTML parser would do this to the line endings, and the hash must match the result.
        let text = "\n\(source)\n"
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let hash = Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
        return ("<script>\(text)</script>", "'sha256-\(hash)'")
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var bridgeReady = false
        var pendingMarkdown: String?
        var workspace = NSWorkspace.shared
        var images: LocalImages?
        var recovery: PageRecovery?
        private(set) var isRetired = false
        /// The load of the app's own template, the only one that may ever fill the page.
        var templateNavigation: WKNavigation?
        /// Set while the app waits for WebKit's question about that load, which it answers only once with yes.
        private var expectedTemplate: URL?

        /// Called when a new page takes the place of this one, and when the window lets go of it.
        func retire() {
            guard !isRetired else { return }
            isRetired = true
            images?.stopAll()
            guard let webView else { return }
            webView.removeFromSuperview() // at once, because the rest has to wait for WebKit
            webView.stopLoading()
            // This ends all scripts and requests of the page, but would also start a new process.
            if (webView as? PageView)?.hasEnded != true { webView.loadHTMLString("", baseURL: nil) }
        }

        /// Paths in the document start at its folder.
        func loadTemplate(for folder: URL) {
            templateNavigation = webView?.loadHTMLString(WebView.renderedTemplate, baseURL: folder)
            // WebKit can write the address in another way, for example without "..", and will ask about that.
            expectedTemplate = webView?.url ?? folder
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === templateNavigation else { return }
            bridgeReady = true
            flush()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            (webView as? PageView)?.hasEnded = true
            if !isRetired { recovery?.processEnded() }
        }

        func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "ready" {
                bridgeReady = true
                flush()
            }
        }

        func flush() {
            guard !isRetired, let webView, let md = pendingMarkdown else { return }
            guard let data = try? JSONSerialization.data(withJSONObject: [md], options: []),
                  let jsonArray = String(data: data, encoding: .utf8) else { return }
            let arg = String(jsonArray.dropFirst().dropLast())
            webView.evaluateJavaScript("window.render(\(arg))", completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard !isRetired else {
                return decisionHandler(navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
            }
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                follow(url)
                decisionHandler(.cancel)
                return
            }
            // Any other page would run without the template's content security policy.
            let isAllowed = expectedTemplate != nil && navigationAction.targetFrame?.isMainFrame == true
                && navigationAction.request.url == expectedTemplate
            if isAllowed { expectedTemplate = nil }
            decisionHandler(isAllowed ? .allow : .cancel)
        }

        private func follow(_ link: URL) {
            switch LinkAction(for: link) {
            case .openOutside(let url):
                workspace.open(url)
            case .openHere(let file):
                workspace.open([file], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
            case .showInFinder(let file):
                workspace.activateFileViewerSelecting([file])
            case .refuse:
                break
            }
        }
    }
}

private final class PageView: WKWebView {
    private var keyboard: NSKeyValueObservation?
    /// The menu would stay on the screen, even without the page.
    private weak var openMenu: NSMenu?
    var hasEnded = false { didSet { openMenu?.cancelTrackingWithoutAnimation() } }

    /// Takes the keyboard whenever nothing else in the window has it, for example when the page before this one is gone.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { openMenu?.cancelTrackingWithoutAnimation() }
        keyboard = window?.observe(\.firstResponder, options: .initial) { [weak self] _, _ in
            DispatchQueue.main.async { // Something else may be about to get it.
                guard let self, let window = self.window, window.firstResponder === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    // WebKit would load a web address that is dropped here, maybe even before the template, and put text into fields.
    override func draggingEntered(_ drag: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingExited(_ drag: NSDraggingInfo?) {}
    override func draggingUpdated(_ drag: NSDraggingInfo) -> NSDragOperation { [] }
    override func prepareForDragOperation(_ drag: NSDraggingInfo) -> Bool { false }
    override func performDragOperation(_ drag: NSDraggingInfo) -> Bool { false }

    /// The page can only be loaded once, so do not offer to reload it.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll { hasEnded || window == nil || $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }
        openMenu = menu
    }

    /// Typing in a field on the page would otherwise add undo steps to the document, which mark it as edited, and
    /// closing it would then try to save it.
    override var undoManager: UndoManager? { nil }
}
