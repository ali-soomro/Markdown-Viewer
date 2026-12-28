import WebKit
import XCTest

/// An invalid diagram should only produce the inline error, which must be readable and point at the mistake.
@MainActor
final class DiagramErrorTests: XCTestCase {
    func testInvalidDiagramLeavesNothingAtTheEndOfThePage() async throws {
        let invalid = ["graph TD\n  A[Open --> B",
                       // Mermaid notices these two mistakes only while it draws.
                       "stateDiagram-v2\n  state Parent {\n    [*] --> Child\n  }\n  Parent: First\n  Parent: Second",
                       "---\nconfig:\n  fontSize: 0\n  sequence:\n    actorFontSize: 0\n---\nsequenceDiagram\n  participant A",
                       // Mermaid takes the task of the first of these two diagrams for its own element "cy".
                       "gantt\n  dateFormat YYYY-MM-DD\n  Task :cy, 2024-01-01, 1d\n```\n\n```mermaid\narchitecture-beta\n  junction a"]
        for diagram in invalid {
            let page = PageHost(markdown: "Edit 0\n\n" + fence(diagram))
            try await assertNothingOutsideTheDocument(on: page, edit: 0, showing: ".mermaid pre")
            for edit in 1...2 {
                page.update(markdown: "Edit \(edit)\n\n" + fence(diagram))
                try await assertNothingOutsideTheDocument(on: page, edit: edit, showing: ".mermaid pre")
            }
            page.update(markdown: "Edit 3\n\n" + fence("graph TD\n  A[Open] --> B"))
            try await assertNothingOutsideTheDocument(on: page, edit: 3, showing: ".mermaid svg")
        }
    }

    /// On a quick reload, Mermaid already draws the next diagram when the page gets the error of the last one.
    func testDiagramsDoNotRemoveEachOtherOrAHeading() async throws {
        let page = PageHost(markdown: "start")
        try await page.wait(until: "document.querySelector('#content p')", timeout: 60)
        // The page may still render "start" again, so this keeps hold of the quote that the diagram is in.
        try await page.evaluate("""
            performance.now = () => 1234; // The ids of the diagrams used to contain the time.
            Math.random = () => 0.5;
            window.render('```mermaid\\ngraph TD; A[Open\\n```');
            window.render('> # dmermaid-1-1234\\n> # dmermaid-2\\n> # dmermaid-i\\n> ```mermaid\\n> graph TD; A[Open]\\n> ```');
            window.__quote = document.querySelector('#content blockquote');
            0
            """)
        try await page.wait(until: "window.__quote.querySelector('.mermaid')", timeout: 60)
        let texts = try await page.evaluate("Array.from(window.__quote.querySelectorAll('h1, .mermaid svg .node'), e => e.textContent.trim())") as? [String]
        XCTAssertEqual(texts, ["dmermaid-1-1234", "dmermaid-2", "dmermaid-i", "Open"])
        let outside = try await page.evaluate("document.querySelectorAll('body > :not(#content)').length") as? Int
        XCTAssertEqual(outside, 0)
    }

    /// A chart keeps the ids that its author gives to the tasks.
    func testDiagramDoesNotRemoveATaskOfAnotherOne() async throws {
        let page = PageHost(markdown: "start")
        try await page.wait(until: "document.querySelector('#content p')", timeout: 60)
        let tasks = ["dMermaid-2", "Mermaid-3", "iMermaid-4"]
        let chart = "gantt\n  dateFormat YYYY-MM-DD\n" + tasks.map { "  Task :\($0), 2024-01-01, 1d\n" }.joined()
        page.update(markdown: "> chart\n\n" + fence(chart) + fence("graph TD\n  A[Open]"))
        let left = try await value(of: """
            document.querySelectorAll('#content blockquote ~ .mermaid svg').length === 2
              ? \(tasks).map(id => document.getElementById(id)?.tagName ?? 'none') : null
            """, on: page) as? [String]
        XCTAssertEqual(left, ["rect", "rect", "rect"])
    }

    func testErrorHasTheDangerColourOfTheTheme() async throws {
        for (appearance, scheme, colour) in [(NSAppearance.Name.darkAqua, "dark", "rgb(248, 81, 73)"), (.aqua, "light", "rgb(209, 36, 47)")] {
            let page = PageHost(markdown: fence("graph TD\n  A[Open --> B"))
            try await page.wait(until: "document.body", timeout: 60) // SwiftUI may add the web view later.
            try page.webView.appearance = NSAppearance(named: appearance)
            let result = try await value(of: """
                matchMedia('(prefers-color-scheme: \(scheme))').matches && document.querySelector('#content .mermaid pre')
                  ? getComputedStyle(document.querySelector('#content .mermaid pre')).color : null
                """, on: page) as? String
            XCTAssertEqual(result, colour)
        }
    }

    /// The parser draws a "---^" line below the one with the mistake, and counts a tab as one character.
    func testCaretIsBelowTheMistake() async throws {
        for diagram in ["graph TD\n  A --> ) and more", "graph TD\n\tA -->\t\t) and more"] {
            let page = PageHost(markdown: fence(diagram))
            let result = try await value(of: """
                (() => {
                  const text = document.querySelector('#content .mermaid pre')?.firstChild;
                  return text && [')', '^'].map(character => {
                    const range = document.createRange();
                    range.setStart(text, text.data.indexOf(character));
                    range.setEnd(text, range.startOffset + 1);
                    return range.getBoundingClientRect().left;
                  });
                })()
                """, on: page) as? [Double]
            let left = try XCTUnwrap(result)
            XCTAssertEqual(left[0], left[1], accuracy: 0.5, diagram)
        }
    }

    private func fence(_ diagram: String) -> String { "```mermaid\n\(diagram)\n```\n" }

    private func assertNothingOutsideTheDocument(on page: PageHost, edit: Int, showing result: String,
                                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let outside = try await value(of: """
            document.querySelector('#content > p')?.textContent === 'Edit \(edit)' && document.querySelector('#content \(result)')
              ? Array.from(document.querySelectorAll('body > :not(#content)'), element => element.outerHTML.slice(0, 80)) : null
            """, on: page) as? [String]
        XCTAssertEqual(outside, [], "Edit \(edit)", file: file, line: line)
    }

    /// Waits until the script has a result. The page is rendered twice when it opens, so the script must check by itself
    /// that the page is ready.
    private func value(of script: String, on page: PageHost) async throws -> Any? {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if let value = try? await page.evaluate(script), !(value is NSNull) { return value }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }
}
