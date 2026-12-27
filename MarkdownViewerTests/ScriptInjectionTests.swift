import XCTest

/// Text in a document must never run as script in the page.
@MainActor
final class ScriptInjectionTests: XCTestCase {
    func testDiagramLabelCannotRunScript() async throws {
        let page = PageHost(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<img src="x" onerror="window.__ran=1"> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "document.querySelector('#content .mermaid svg')")
        try await assertMarkerStaysUnset(page)
    }

    func testInlineEventHandlerInThePageDoesNotRun() async throws {
        let page = PageHost(markdown: "text")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.evaluate("""
        document.getElementById('content').innerHTML = '<img src="x:" onerror="window.__ran=1">'; 0
        """)
        try await assertMarkerStaysUnset(page)
    }

    func testInlineScriptElementWithoutTheNonceDoesNotRun() async throws {
        let page = PageHost(markdown: "text")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.evaluate("""
        { const s = document.createElement('script'); s.textContent = 'window.__ran=1'; document.body.append(s); } 0
        """)
        try await assertMarkerStaysUnset(page)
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

    private func assertMarkerStaysUnset(_ page: PageHost, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(nanoseconds: 400_000_000)
        let ran = try await page.evaluate("typeof window.__ran !== 'undefined'") as? Bool
        XCTAssertEqual(ran, false, "Script from the document ran in the page", file: file, line: line)
    }
}
