import WebKit
import XCTest

/// Clicks links in the real page, with a stand-in for the system that only writes down what it is asked to do.
@MainActor
final class LinkClickTests: XCTestCase {
    func testClicksAskTheSystemForNoMoreThanTheLinkMayDo() async throws {
        var folder = FileManager.default.temporaryDirectory.appendingPathComponent("links \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = folder.resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = folder.appendingPathComponent("my notes.md")
        let script = folder.appendingPathComponent("setup.command")
        for file in [notes, script] { try Data().write(to: file) }

        let page = PageHost(markdown: """
            [1](smb://host.invalid/share) [2](x-apple.systempreferences:x)
            [3](https://example.invalid/) [4](mailto:someone@example.invalid) [5](<my notes.md>) [6](setup.command)
            """, baseDirectory: folder)
        try await page.wait(until: "document.querySelectorAll('#content a').length === 6", timeout: 60)
        let webView = try page.webView
        let coordinator = try XCTUnwrap(webView.navigationDelegate as? WebView.Coordinator)
        let workspace = RecordingWorkspace()
        coordinator.workspace = workspace
        let decisions = DecisionRecorder(coordinator)
        webView.navigationDelegate = decisions

        for index in 0..<6 {
            try await page.evaluate("document.querySelectorAll('#content a')[\(index)].click()")
            let deadline = ContinuousClock.now + .seconds(60)
            while decisions.policies.count <= index, ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(decisions.policies, Array(repeating: .cancel, count: 6))
        XCTAssertEqual(workspace.requests, [
            "open https://example.invalid/", "open mailto:someone@example.invalid",
            "open \(notes.absoluteString) in \(Bundle.main.bundlePath)", "show \(script.absoluteString)"
        ])
    }
}

/// Lets the app decide about every click, and writes down the answer.
private final class DecisionRecorder: NSObject, WKNavigationDelegate {
    private let coordinator: WebView.Coordinator
    private(set) var policies: [WKNavigationActionPolicy] = []

    init(_ coordinator: WebView.Coordinator) { self.coordinator = coordinator }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        coordinator.webView(webView, decidePolicyFor: navigationAction) { policy in
            self.policies.append(policy)
            decisionHandler(policy)
        }
    }
}

/// Does nothing itself, so that a test never opens anything.
private final class RecordingWorkspace: NSWorkspace {
    private(set) var requests: [String] = []

    override func open(_ url: URL) -> Bool {
        requests.append("open \(url.absoluteString)")
        return true
    }

    override func open(_ urls: [URL], withApplicationAt application: URL, configuration: NSWorkspace.OpenConfiguration,
                       completionHandler: ((NSRunningApplication?, Error?) -> Void)? = nil) {
        requests.append("open \(addresses(urls)) in \(application.path)")
    }

    override func activateFileViewerSelecting(_ urls: [URL]) {
        requests.append("show \(addresses(urls))")
    }

    private func addresses(_ urls: [URL]) -> String { urls.map(\.absoluteString).joined(separator: " ") }
}
