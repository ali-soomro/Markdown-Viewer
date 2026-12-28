import XCTest

/// Raw HTML is shown as text, but comments in the usual places are hidden.
@MainActor
final class CommentTests: XCTestCase {
    func testCommentsOnLinesOfTheirOwnAreHidden() async throws {
        for comment in ["<!-- a -->", "<!---->", "<!-->", "  <!-- a -->  ", "<!-- `a` [b](c) <b> -- <!-- d -->", "<!--\n# a\n\n- b\n\n```\n-->"] {
            for (before, after) in [("text", "more"), ("text\n", "\nmore")] {
                let html = try await render("\(before)\n\(comment)\n\(after)")
                XCTAssertEqual(html, "<p>text</p>\n<p>more</p>", comment)
            }
        }
        let afterItem = try await render("- text\n<!-- a\nb -->\n\nmore")
        XCTAssertEqual(afterItem, "<ul>\n<li>text</li>\n</ul>\n<p>more</p>")
        let inBlocks = try await render("> <!--\n> a\n> -->\n\n- b\n  <!-- c -->\n- d")
        XCTAssertEqual(inBlocks, "<blockquote></blockquote>\n<ul>\n<li>b</li>\n<li>d</li>\n</ul>")
    }

    func testCommentsAtTheEndOfATextAreHidden() async throws {
        let html = try await render("""
            ## Title  <!-- omit in toc -->

            Some `code` and
            text <!-- a, b: "c" -->

            - item <!-- d -->

            | cell <!-- e --> | <!-- f --> |
            |---|---|
            """)
        XCTAssertEqual(html, """
            <h2 id="title" tabindex="-1">Title</h2>
            <p>Some <code>code</code> and
            text</p>
            <ul>
            <li>item</li>
            </ul>
            <table>
            <thead>
            <tr>
            <th>cell</th>
            <th></th>
            </tr>
            </thead>
            </table>
            """)
    }

    func testOtherCommentsStayAsText() async throws {
        for text in ["a <!-- b --> c", "<!-- a --> b", "<!-- a\n\nb", "<!-- a\nb --> c", "a <!-- b\nc -->", "a<!-- b -->",
                     "a \\<!-- b -->", "a <!-- b --\\>", "`a <!-- b` -->", "[a <!-- b](c) -->", "<https://a.b/ <!-- c> -->",
                     "    <!-- a -->", "```\n<!-- a -->\n```", "- <!-- a\n\nb -->"] {
            let html = try await render(text)
            // Without the "!", these are no comments, but otherwise read in the same way.
            let similar = try await render(text.replacingOccurrences(of: "<!--", with: "<?--"))
            XCTAssertEqual(html, similar?.replacingOccurrences(of: "&lt;?--", with: "&lt;!--"), text)
            XCTAssertTrue(html?.contains("&lt;!--") == true, html ?? "nil")
        }
    }

    /// Counts the characters that are looked at, because a slow computer must not fail the test.
    func testManyUnfinishedCommentsAreFast() async throws {
        for (line, end) in [("<!-- a\n\n", ""), ("<!-- a\n\n", "--> b"), ("<!-- ", ""), ("> <!-- a\n", "\n-->")] {
            let looked = try await evaluate("""
                { const original = String.prototype.indexOf; let looked = 0;
                  String.prototype.indexOf = function (text, from = 0) {
                    const at = original.call(this, text, from);
                    if (text === '-->') looked += (at < 0 ? this.length : at) - from;
                    return at;
                  };
                  const text = \(try json(line)).repeat(1000) + \(try json(end));
                  window.render(text);
                  String.prototype.indexOf = original;
                  looked / text.length; }
                """) as? Double
            XCTAssertLessThan(try XCTUnwrap(looked), 10, line)
        }
    }

    private var page: PageHost?

    private func render(_ markdown: String) async throws -> String? {
        try await evaluate("window.render(\(try json(markdown))); document.getElementById('content').innerHTML.trim()") as? String
    }

    /// Renders and reads in one step, so that nothing can change the page in between.
    private func evaluate(_ script: String) async throws -> Any? {
        if page == nil {
            page = PageHost(markdown: "ready")
            try await page?.wait(until: "document.readyState === 'complete' && document.querySelector('#content p')", timeout: 30)
        }
        return try await page?.evaluate(script)
    }

    private func json(_ text: String) throws -> String {
        String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
    }
}
