import XCTest

/// A link such as "#setup" scrolls to that heading. It used to open the document's folder.
@MainActor
final class HeadingLinkTests: XCTestCase {
    private let filler = String(repeating: "Some text.\n\n", count: 100)

    func testScrollsToTheHeading() async throws {
        let cases = [
            ("#setup", "# Setup"),
            ("#setup", "## Setup"),
            ("#setup", "### Setup"),
            ("#setup", "#### Setup"),
            ("#setup", "##### Setup"),
            ("#%73etup", "## Setup"),
            ("#über-uns", "## Über uns"),
            ("#%C3%BCber-uns", "## Über uns"),
            ("#same-1", "## Same\n\n\(filler)## Same"),
            ("#quoted", "> ###### Quoted"),
            ("#content", "## Content"),
            ("#top", "## Top"),
        ]
        for (link, heading) in cases {
            let page = try await openPage("[**Go**](\(link))\n\n\(filler)\(heading)\n\n\(filler)")
            try await page.evaluate("document.querySelector('a strong').click()")
            let state = try await page.evaluate("[stopped, Math.abs(lastHeading().getBoundingClientRect().top) < 2]") as? [Bool]
            XCTAssertEqual(state, [true, true], link)
        }
    }

    func testScrollsToTheTop() async throws {
        for (link, heading) in [("#", "## 🚀"), ("#top", "## Setup"), ("#Top", "## Top")] {
            let page = try await openPage("\(filler)[Go](\(link))\n\n\(heading)")
            let position = try await page.evaluate("scrollTo(0, 500); const y = scrollY; document.querySelector('a').click(); [stopped, y, scrollY]")
            XCTAssertEqual(position as? [Int], [1, 500, 0], link)
        }
    }

    func testStaysWhereItIsWithoutSuchAHeading() async throws {
        for link in ["#missing", "#%ff"] {
            let page = try await openPage("\(filler)[Go](\(link))\n\n\(filler)## Setup")
            let position = try await page.evaluate("""
                var errors = 0;
                window.addEventListener('error', () => { errors++; });
                scrollTo(0, 500);
                document.querySelector('a').click();
                [stopped, scrollY, errors]
                """)
            XCTAssertEqual(position as? [Int], [1, 500, 0], link)
        }
    }

    func testIgnoresDiagrams() async throws {
        let diagram = "```mermaid\nflowchart LR\n  A[\"<h2 id='setup'>Label</h2>\"] --> B[\"<a href='#setup'>Go</a>\"]\n```"
        let page = try await openPage("[Go](#setup)\n\n\(filler)\(diagram)\n\n\(filler)## Setup\n\n\(filler)")
        // At once, because another render would replace the diagram.
        try await page.wait(until: "document.querySelector('.mermaid h2#setup') && (document.querySelector('.mermaid a').click(), true)", timeout: 60)
        let inDiagram = try await page.evaluate("[stopped, scrollY]")
        XCTAssertEqual(inDiagram as? [Int], [0, 0])
        // Mermaid draws at the end of the page before the diagram gets its place.
        let whileDrawing = try await page.evaluate("""
            stopped = null;
            document.body.append(Object.assign(document.createElement('div'), { id: 'content', innerHTML: '<a href="#setup">Go</a>' }));
            document.body.lastChild.firstChild.click();
            [stopped, scrollY]
            """)
        XCTAssertEqual(whileDrawing as? [Int], [0, 0])
        let reached = try await page.evaluate("document.querySelector('p a').click(); Math.abs(lastHeading().getBoundingClientRect().top) < 2")
        XCTAssertEqual(reached as? Bool, true)
    }

    func testLeavesOtherLinksAlone() async throws {
        for link in ["other.md", "other.md#setup", "./#setup", "https://example.com/#setup"] {
            let page = try await openPage("[Go](\(link))\n\n\(filler)## Setup\n\n\(filler)")
            let state = try await page.evaluate("document.querySelector('a').click(); [stopped, scrollY]")
            XCTAssertEqual(state as? [Int], [0, 0], link)
        }
    }

    func testReloadDoesNotUndoTheJumpToTheTop() async throws {
        let page = try await openPage("\(filler)[Go](#)\n\n\(filler)")
        let before = try await page.evaluate("scrollTo(0, 500); const y = scrollY; render(__lastMarkdown); document.querySelector('a').click(); y")
        XCTAssertEqual(before as? Int, 500)
        try await waitForFrames(page)
        let after = try await page.evaluate("scrollY")
        XCTAssertEqual(after as? Int, 0)
    }

    func testReloadDoesNotUndoTheJump() async throws {
        let page = try await openPage("[Go](#setup)\n\n\(filler)## Setup\n\n\(filler)")
        // Two reloads before the next frame, then the click.
        try await page.evaluate("render(__lastMarkdown); render(__lastMarkdown); document.querySelector('a').click()")
        try await waitForFrames(page)
        let reached = try await page.evaluate("Math.abs(lastHeading().getBoundingClientRect().top) < 2")
        XCTAssertEqual(reached as? Bool, true)
    }

    func testReloadKeepsThePositionWithoutAJump() async throws {
        let page = try await openPage("[Go](#missing)\n\n\(filler)")
        // All text is new and twice as long after the reload, so the same relative position is further down.
        let atOnce = try await page.evaluate("""
            const bottom = () => document.documentElement.scrollHeight - innerHeight;
            scrollTo(0, bottom() / 2);
            render((__lastMarkdown + '\\n\\n' + __lastMarkdown).replaceAll('Some', 'Other'));
            var isKept = () => Math.abs(scrollY - bottom() / 2) < 3;
            var before = isKept();
            document.querySelector('a').click();
            [before, isKept()]
            """)
        XCTAssertEqual(atOnce as? [Bool], [true, true])
        try await waitForFrames(page)
        let kept = try await page.evaluate("[stopped, isKept()]")
        XCTAssertEqual(kept as? [Bool], [true, true])
    }

    /// Notes whether the page itself handled a click, and then stops the click so that no test opens anything.
    private func openPage(_ markdown: String) async throws -> PageHost {
        let page = PageHost(markdown: markdown, baseDirectory: URL(fileURLWithPath: "/tmp/docs/", isDirectory: true))
        try await page.wait(until: "document.querySelector('#content a')", timeout: 60)
        // The document is rendered once more when the page has finished loading.
        for _ in 0..<3000 where try page.webView.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        try await page.evaluate("""
            var stopped = null;
            window.addEventListener('click', event => { stopped = event.defaultPrevented; event.preventDefault(); });
            var lastHeading = () => Array.from(document.querySelectorAll('#content :is(h1, h2, h3, h4, h5, h6)')).pop();
            """)
        try await waitForFrames(page)
        return page
    }

    /// Lets the page finish what it does in the next frame.
    private func waitForFrames(_ page: PageHost) async throws {
        try await page.evaluate("var framesDone = false; requestAnimationFrame(() => requestAnimationFrame(() => { framesDone = true; }));")
        try await page.wait(until: "framesDone", timeout: 60)
    }
}
