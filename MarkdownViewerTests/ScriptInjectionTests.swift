import WebKit
import XCTest

/// Text in a document must never run as script in the page, or replace the page.
@MainActor
final class ScriptInjectionTests: XCTestCase {
    func testDiagramLabelCannotRunScript() async throws {
        let page = try await PageHost.recordingBlocked()
        page.update(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<img src="data:,broken" onerror="window.__ran=1"> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "document.querySelector('#content .mermaid svg')")
        try await assertScriptBlocked("script-src-attr inline", on: page)
    }

    func testInlineEventHandlerInThePageDoesNotRun() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const c = document.getElementById('content');
          c.innerHTML = '<p onclick="window.__ran=1">x</p>';
          c.firstChild.dispatchEvent(new Event('click')); } 0
        """)
        try await assertScriptBlocked("script-src-attr inline", on: page)
    }

    func testInlineScriptElementDoesNotRun() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const s = document.createElement('script'); s.textContent = 'window.__ran=1'; document.body.append(s); } 0
        """)
        try await assertScriptBlocked("script-src-elem inline", on: page)
    }

    /// The page must not hold a secret that lets other scripts run: styles in a document could read it.
    func testScriptCannotBorrowThePermissionOfTheBundledScripts() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const s = document.createElement('script'); s.textContent = 'window.__ran=1';
          for (const a of document.querySelector('head script').attributes) s.setAttribute(a.name, a.value);
          document.body.append(s); } 0
        """)
        try await assertScriptBlocked("script-src-elem inline", on: page)
    }

    func testScriptFromElsewhereIsRefused() async throws {
        let script = Data("window.__ran=1".utf8)
        let server = try await LocalServer(["/x.js": ("text/javascript", script)])
        defer { server.stop() }
        for (source, reported) in [("'http://\(server.host)/x.js'", "http://\(server.host)/x.js"),
                                   ("'https://\(server.host)/x.js'", "https://\(server.host)/x.js"),
                                   ("'data:text/javascript,window.__ran=1'", "data"),
                                   ("URL.createObjectURL(new Blob(['window.__ran=1']))", "blob")] {
            let page = try await PageHost.recordingBlocked()
            try await page.evaluate("{ const s = document.createElement('script'); s.src = \(source); document.body.append(s); } 0")
            try await assertScriptBlocked("script-src-elem \(reported)", on: page)
        }
        XCTAssertEqual(server.requests, [])
    }

    func testTextCannotBeEvaluatedAsScript() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("try { eval('window.__ran=1') } catch (_) {} 0")
        try await assertScriptBlocked("script-src eval", on: page)
    }

    /// Also covers sources that WebKit refuses for other reasons today, such as local files.
    func testPolicyAllowsOnlyTheBundledScriptsAndResources() async throws {
        let page = try await PageHost.recordingBlocked()
        let policy = try await page.evaluate("document.querySelector('meta[http-equiv]').content") as? String
        let directives = try XCTUnwrap(policy).components(separatedBy: "; ")
        let script = try XCTUnwrap(directives.first { $0.hasPrefix("script-src ") })
        let sources = script.split(separator: " ").dropFirst()
        XCTAssertEqual(sources.count, 6)
        XCTAssertEqual(sources.filter { !$0.hasPrefix("'sha256-") }, [])
        // AllowedContentTests covers what these may load.
        let resources = ["style-src", "img-src", "font-src", "media-src"]
        let others = directives.filter { $0 != script && !resources.contains($0.components(separatedBy: " ")[0]) }
        XCTAssertEqual(others, ["default-src 'none'", "base-uri 'none'", "form-action 'none'"])
    }

    func testPageCannotEmbedPagesOrSendAnything() async throws {
        let server = try await LocalServer()
        defer { server.stop() }
        let address = "http://\(server.host)/"
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const c = document.getElementById('content');
          c.innerHTML = '<iframe src="\(address)"></iframe><object data="\(address)"></object><base href="\(address)"><form action="\(address)"></form>';
          c.querySelector('form').submit();
          fetch('\(address)').catch(() => {}); } 0
        """)
        for directive in ["frame-src", "object-src", "base-uri", "form-action", "connect-src"] {
            // For frames only the start of the address is reported.
            try await page.wait(until: "window.__blocked.some(b => b.startsWith('\(directive) http://\(server.host)'))")
        }
        XCTAssertEqual(server.requests, [])
    }

    /// The HTML parser changes line endings before the script is compared with its hash.
    func testBundledScriptWithOtherLineEndingsIsAllowed() async throws {
        let script = WebView.inlineScript("window.a = 1\r\nwindow.b = 2\rwindow.c = 3\r")
        let webView = WKWebView()
        webView.loadHTMLString("""
        <meta http-equiv="Content-Security-Policy" content="script-src \(script.hash)">\(script.element)<p id="end">
        """, baseURL: nil)
        var sum: Int?
        for _ in 0..<250 where sum == nil {
            sum = try await webView.evaluateJavaScript("document.getElementById('end') ? (window.a + window.b + window.c || 0) : null") as? Int
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(sum, 6)
    }

    func testDiagramCannotRedirectThePage() async throws {
        try await forEachDestination { page, destination in
            page.update(markdown: """
            start

            ```mermaid
            sequenceDiagram
                participant A as Alice<meta http-equiv="refresh" content="0,\(destination)"> $$x$$
                A->>A: hello
            ```
            """)
        }
    }

    func testPageScriptCannotNavigateAway() async throws {
        try await forEachDestination { page, destination in
            try await page.evaluate("location.href = '\(destination)'; 0")
        }
    }

    func testNoKindOfAddressReplacesThePage() async throws {
        for address in ["http://127.0.0.1/", "https://127.0.0.1/", "data:text/html,elsewhere", "file:///", "blob:null/x"] {
            let page = try await PageHost.recordingBlocked()
            let navigations = try NavigationRecorder(page)
            try page.webView.load(URLRequest(url: try XCTUnwrap(URL(string: address))))
            try await navigations.assertRefused(address, on: page)
        }
    }

    func testReloadIsRefused() async throws {
        let page = try await PageHost.recordingBlocked()
        let navigations = try NavigationRecorder(page)
        let address = try XCTUnwrap(try page.webView.url?.absoluteString)
        try page.webView.reload()
        try await navigations.assertRefused(address, on: page)
    }

    /// The policy does not stop a frame that brings its own text along.
    func testFrameInADiagramIsRefused() async throws {
        let page = try await PageHost.recordingBlocked()
        let navigations = try NavigationRecorder(page)
        page.update(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<iframe srcdoc="x"></iframe> $$x$$
            A->>A: hello
        ```
        """)
        try await navigations.assertRefused("about:srcdoc", on: page)
    }

    func testDiagramsStillWork() async throws {
        let page = PageHost(markdown: """
        ```mermaid
        graph TD
            A[One] --> B[Two]
        ```

        ```mermaid
        sequenceDiagram
            A->>B: hello
        ```
        """)
        try await page.wait(until: "document.querySelectorAll('#content .mermaid svg').length === 2")
        // The diagram's own <style> must still apply: its text is not left at the page's font size/black boxes.
        let fill = try await page.evaluate("getComputedStyle(document.querySelector('#content .mermaid .node rect')).fill") as? String
        XCTAssertNotEqual(fill, "rgb(0, 0, 0)")
    }

    func testCodeIsColoredInLightAndDarkMode() async throws {
        let page = PageHost(markdown: "```swift\nlet x = 1\n```")
        for (appearance, isDark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
            try page.webView.appearance = NSAppearance(named: appearance)
            try await page.wait(until: """
            matchMedia('(prefers-color-scheme: dark)').matches === \(isDark) &&
            (k => k && getComputedStyle(k).color !== getComputedStyle(k.closest('code')).color)(document.querySelector('#content .hljs-keyword'))
            """)
        }
    }

    /// Tries to leave a page for an empty one and for one on a server, and checks that neither replaces the document.
    private func forEachDestination(line: UInt = #line, _ leave: (PageHost, String) async throws -> Void) async throws {
        let server = try await LocalServer(["/": ("text/html", Data("<p>elsewhere".utf8))])
        defer { server.stop() }
        for destination in ["about:blank", "http://\(server.host)/"] {
            let page = try await PageHost.recordingBlocked()
            let navigations = try NavigationRecorder(page)
            try await page.evaluate("window.__same = true; 0")
            try await leave(page, destination)
            try await navigations.assertRefused(destination, on: page, line: line)
            try await page.wait(until: "window.__same && document.getElementById('content').textContent.includes('start')", line: line)
        }
        XCTAssertEqual(server.requests, [], line: line)
    }

    /// Waits until exactly this was blocked, or the script ran.
    private func assertScriptBlocked(_ expected: String, on page: PageHost, line: UInt = #line) async throws {
        try await page.wait(until: "window.__blocked.includes('\(expected)') || window.__ran", line: line)
        let ran = try await page.evaluate("Boolean(window.__ran)") as? Bool
        XCTAssertEqual(ran, false, "Script from the document ran in the page", line: line)
    }
}
