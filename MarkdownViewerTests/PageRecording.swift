import WebKit
import XCTest

extension PageHost {
    /// A page that shows this after it has loaded. While it loads, it is rendered twice, so a test could look at the first.
    static func loaded(markdown: String) async throws -> PageHost {
        let page = PageHost(markdown: "not yet")
        try await page.wait(until: "document.querySelector('#content p')", timeout: 30)
        try await page.settle()
        page.update(markdown: markdown)
        try await page.wait(until: "!document.getElementById('content').textContent.includes('not yet')", timeout: 30)
        return page
    }

    /// Opens a page that records what its content security policy blocks, such as "img-src http://example.com/a.png".
    static func recordingBlocked() async throws -> PageHost {
        let page = PageHost(markdown: "start")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.settle()
        try await page.evaluate("""
        window.__blocked = [];
        document.addEventListener('securitypolicyviolation', e => window.__blocked.push(e.effectiveDirective + ' ' + e.blockedURI)); 0
        """)
        return page
    }
}

/// Passes everything on to the page's real navigation delegate, and records what becomes of each navigation.
@MainActor
final class NavigationRecorder: NSObject, WKNavigationDelegate {
    private let coordinator: WebView.Coordinator
    private(set) var decisions: [(url: URL?, policy: WKNavigationActionPolicy)] = []
    private(set) var commits = 0

    init(_ page: PageHost) throws {
        coordinator = try page.coordinator
        super.init()
        try page.webView.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        coordinator.webView(webView, decidePolicyFor: navigationAction) { policy in
            self.decisions.append((navigationAction.request.url, policy))
            decisionHandler(policy)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { commits += 1 }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || WebView.Coordinator.instancesRespond(to: selector)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? { coordinator }

    /// Waits for the page to try to go to the address, then checks that it was refused and the document is still there.
    func assertRefused(_ url: String, on page: PageHost, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<250 where decisions.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        // An allowed navigation shows its page only a while after the decision.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(decisions.isEmpty, "Nothing tried to navigate, so this proves nothing", file: file, line: line)
        for decision in decisions {
            XCTAssertEqual(decision.url?.absoluteString, url, file: file, line: line)
            XCTAssertEqual(decision.policy, .cancel, file: file, line: line)
        }
        XCTAssertEqual(commits, 0, "Another page was shown", file: file, line: line)
        XCTAssertEqual(try page.webView.isLoading, false, file: file, line: line)
        let text = try await page.evaluate("document.getElementById('content')?.textContent.trim()") as? String
        XCTAssertEqual(text?.isEmpty, false, "The document is gone", file: file, line: line)
        decisions = []
    }
}

/// The page's own coordinator, which notes what it does from the first moment on.
@MainActor
final class RecordingCoordinator: WebView.Coordinator {
    private(set) var decisions: [(url: URL?, policy: WKNavigationActionPolicy)] = []
    private(set) var commits = 0
    private(set) var renders = 0
    /// How many decisions were made before the template had finished loading.
    private(set) var decisionsBeforeFinish: Int?
    /// An address that is loaded before the template, which has to wait until the app was asked about this one.
    var competitor: URL?
    /// What the coordinator says if it is asked about the template once more, right after it has allowed it.
    private(set) var policyForARepeat: WKNavigationActionPolicy?
    /// The address of a frame that is there before anything else in the page.
    var firstFrame: String?
    /// The decision about that frame, which it only gets from `answerFirstFrame`. Until then, the page cannot finish loading.
    private(set) var answerForFirstFrame: (() -> Void)?

    /// The document that the page shows from the moment it has finished loading.
    var lastMarkdown: String?

    /// Runs before anything else in the page.
    var firstScript: String?

    override weak var webView: WKWebView? {
        didSet {
            if let firstScript {
                webView?.configuration.userContentController.addUserScript(
                    WKUserScript(source: firstScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            guard let firstFrame else { return }
            let source = "{ const f = document.createElement('iframe'); f.src = '\(firstFrame)'; document.documentElement.append(f); }"
            webView?.configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
    }

    /// Set this to load the template only at `releaseTemplate`.
    var holdsTemplate = false
    private(set) var heldTemplate: URL?

    func releaseTemplate() {
        if let heldTemplate { super.loadTemplate(for: heldTemplate) }
    }

    /// Set this to let WebKit wait for the answers to its questions until `releaseQuestions`.
    var holdsQuestions = false
    private(set) var heldQuestions: [() -> Void] = []

    func releaseQuestions() {
        holdsQuestions = false
        for question in heldQuestions { question() }
        heldQuestions = []
    }

    override func loadTemplate(for folder: URL) {
        if holdsTemplate { return heldTemplate = folder }
        guard let competitor else { return super.loadTemplate(for: folder) }
        webView?.load(URLRequest(url: competitor))
        Task {
            for _ in 0..<1500 where decisions.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
            super.loadTemplate(for: folder)
        }
    }

    override func flush() {
        renders += 1
        super.flush()
    }

    override func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if holdsQuestions {
            return heldQuestions.append { self.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler) }
        }
        super.webView(webView, decidePolicyFor: navigationAction) { policy in
            self.decisions.append((navigationAction.request.url, policy))
            if policy == .allow, self.policyForARepeat == nil {
                super.webView(webView, decidePolicyFor: navigationAction) { self.policyForARepeat = $0 }
            }
            if navigationAction.request.url?.absoluteString == self.firstFrame {
                self.answerForFirstFrame = { decisionHandler(policy) }
            } else {
                decisionHandler(policy)
            }
        }
    }

    /// WebKit needs an answer to every question, so call this even if the test fails. Later questions are answered at once.
    func answerFirstFrame() {
        let answer = answerForFirstFrame
        (firstFrame, answerForFirstFrame) = (nil, nil)
        answer?()
    }

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if decisionsBeforeFinish == nil {
            decisionsBeforeFinish = decisions.count
            if let lastMarkdown { pendingMarkdown = lastMarkdown }
        }
        super.webView(webView, didFinish: navigation)
    }

    @objc func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { commits += 1 }
}
