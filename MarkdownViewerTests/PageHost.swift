import SwiftUI
import WebKit
import XCTest

/// Reports itself as visible so WebKit runs animation frames, but is never put on screen.
private final class HiddenWindow: NSWindow {
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }
}

/// Hosts the app's real `WebView`, alone or inside another view, without showing a window.
@MainActor
final class PageHost {
    private let window: NSWindow
    private let hosting: NSHostingView<AnyView>

    convenience init(markdown: String, baseDirectory: URL? = nil, size: NSSize = NSSize(width: 900, height: 700)) {
        self.init(WebView(markdown: markdown, baseDirectory: baseDirectory), size: size)
    }

    init(_ view: some View, size: NSSize = NSSize(width: 900, height: 700)) {
        let frame = NSRect(origin: .zero, size: size)
        hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = frame
        window = HiddenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
    }

    var webView: WKWebView {
        get throws {
            // SwiftUI may add it later, so this must not record a failure while `wait` still polls.
            guard let webView = Self.firstWebView(in: hosting) else { throw CocoaError(.coderValueNotFound) }
            return webView
        }
    }

    var coordinator: WebView.Coordinator {
        get throws { try XCTUnwrap(try webView.navigationDelegate as? WebView.Coordinator) }
    }

    func update(markdown: String, baseDirectory: URL? = nil) {
        update(WebView(markdown: markdown, baseDirectory: baseDirectory))
    }

    func update(_ view: some View) {
        hosting.rootView = AnyView(view)
        hosting.layoutSubtreeIfNeeded()
    }

    @discardableResult
    func evaluate(_ script: String) async throws -> Any? {
        let webView = try self.webView
        return try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: value) }
            }
        }
    }

    /// Polls until the JavaScript expression is true, or fails the test.
    func wait(until condition: String, timeout: TimeInterval = 5,
              file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if (try? await evaluate("Boolean(\(condition))")) as? Bool == true { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for: \(condition)", file: file, line: line)
    }

    /// Waits until loading and the scroll restore that follows each render are over.
    func settle(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait(until: "document.readyState === 'complete'", file: file, line: line)
        let deadline = ContinuousClock.now + .seconds(30)
        while try webView.isLoading {
            // The page is rendered once more when it has loaded, so nothing after this would be certain.
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await evaluate("window.__settled = false; requestAnimationFrame(() => requestAnimationFrame(() => { window.__settled = true })); 0")
        try await wait(until: "window.__settled", file: file, line: line)
    }

    private static func firstWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let found = firstWebView(in: subview) { return found }
        }
        return nil
    }
}
