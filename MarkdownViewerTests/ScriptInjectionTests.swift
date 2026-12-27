import XCTest

/// Text in a document must never run as script in the page.
@MainActor
final class ScriptInjectionTests: XCTestCase {
    func testDiagramLabelCannotRunScript() async throws {
        let page = try await openRecordingPage()
        page.update(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<img src="x" onerror="window.__ran=1"> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "document.querySelector('#content .mermaid svg')")
        try await page.wait(until: "window.__blocked.length > 0 || window.__ran")
        try await assertNothingRan(page)
    }

    func testInlineEventHandlerInThePageDoesNotRun() async throws {
        let page = try await openRecordingPage()
        try await page.evaluate("""
        { const c = document.getElementById('content');
          c.innerHTML = '<p onclick="window.__ran=1">x</p>';
          c.firstChild.dispatchEvent(new Event('click')); } 0
        """)
        try await page.wait(until: "window.__blocked.length > 0 || window.__ran")
        try await assertNothingRan(page)
    }

    func testInlineScriptElementWithoutTheNonceDoesNotRun() async throws {
        let page = try await openRecordingPage()
        try await page.evaluate("""
        { const s = document.createElement('script'); s.textContent = 'window.__ran=1'; document.body.append(s); } 0
        """)
        try await page.wait(until: "window.__blocked.length > 0 || window.__ran")
        try await assertNothingRan(page)
    }

    func testDiagramCannotRedirectThePage() async throws {
        let page = try await openRecordingPage()
        let refused = expectation(description: "redirect refused")
        try page.coordinator.didRefuseNavigation = { url in
            XCTAssertEqual(url.absoluteString, "about:blank")
            refused.fulfill()
        }
        page.update(markdown: """
        still here

        ```mermaid
        sequenceDiagram
            participant A as Alice<meta http-equiv="refresh" content="0,about:blank"> $$x$$
            A->>A: hello
        ```
        """)
        await fulfillment(of: [refused], timeout: 5)
        try await page.wait(until: "document.getElementById('content')?.textContent.includes('still here')")
    }

    func testPageScriptCannotNavigateAway() async throws {
        let page = try await openRecordingPage()
        let refused = expectation(description: "navigation refused")
        try page.coordinator.didRefuseNavigation = { _ in refused.fulfill() }
        try await page.evaluate("location.href = 'about:blank'; 0")
        await fulfillment(of: [refused], timeout: 5)
        try await page.wait(until: "document.getElementById('content')?.textContent.includes('start')")
    }

    func testEachPageGetsItsOwnNonce() async throws {
        let first = PageHost(markdown: "a"), second = PageHost(markdown: "b")
        let script = "document.querySelector('script')?.nonce || ''"
        for page in [first, second] { try await page.wait(until: "document.querySelector('#content p')") }
        let a = try await first.evaluate(script) as? String
        let b = try await second.evaluate(script) as? String
        XCTAssertGreaterThanOrEqual(a?.count ?? 0, 16)
        XCTAssertNotEqual(a, b)
    }

    func testDiagramsAndHighlightingStillWork() async throws {
        let page = PageHost(markdown: """
        ```swift
        let x = 1
        ```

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
        try await page.wait(until: "document.querySelector('#content code.hljs .hljs-keyword')")
        // The diagram's own <style> must still apply: its text is not left at the page's font size/black boxes.
        let fill = try await page.evaluate("getComputedStyle(document.querySelector('#content .mermaid .node rect')).fill") as? String
        XCTAssertNotEqual(fill, "rgb(0, 0, 0)")
    }

    /// A page that records every script the content security policy blocks.
    private func openRecordingPage() async throws -> PageHost {
        let page = PageHost(markdown: "start")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.settle()
        try await page.evaluate("""
        window.__blocked = [];
        document.addEventListener('securitypolicyviolation', e => window.__blocked.push(e.effectiveDirective)); 0
        """)
        return page
    }

    private func assertNothingRan(_ page: PageHost, line: UInt = #line) async throws {
        let ran = try await page.evaluate("typeof window.__ran !== 'undefined'") as? Bool
        let blocked = try await page.evaluate("window.__blocked.some(d => d.startsWith('script-src'))") as? Bool
        XCTAssertEqual(ran, false, "Script from the document ran in the page", line: line)
        XCTAssertEqual(blocked, true, "The script was never attempted, so this proves nothing", line: line)
    }
}
