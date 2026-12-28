import XCTest

/// Raw HTML is shown as text, but comments in the two usual places are hidden.
@MainActor
final class CommentTests: XCTestCase {
    func testCommentsOnLinesOfTheirOwnAreHidden() async throws {
        for comment in ["<!-- a -->", "<!---->", "<!-->", "<!--->", "   <!-- a -->  ", "<!-- `a` [b](c) <b> -- <!-- d -->",
                        "<!--\n# a\n\n- b\n\n```\n-->", "<!-- a | b -->\n<!--\n--- | --- -->"] {
            for (before, after) in [("text", "more"), ("text\n", "\nmore")] {
                let html = try await render("\(before)\n\(comment)\n\(after)")
                XCTAssertEqual(html, "<p>text</p>\n<p>more</p>", comment)
            }
        }
        let notATable = try await render("<!-- a | b -->\n--- | ---")
        XCTAssertEqual(notATable, "<p>--- | ---</p>")
    }

    func testCommentsAtTheEndOfAHeadingAreHidden() async throws {
        for heading in ["## A `b`  <!-- omit in toc -->", "## A `b` <!-->", "## A `b` <!--->", "## A `b` <!-- c, d: \"e\" --> ##",
                        "A `b` <!-- c -->\n---"] {
            let html = try await render(heading)
            XCTAssertEqual(html, #"<h2 id="a-b" tabindex="-1">A <code>b</code></h2>"#, heading)
        }
    }

    func testOtherCommentsStayAsText() async throws {
        for text in ["a <!-- b -->", "<!-- a --> b", "<!-- a\n\nb", "<!-- a\nb --> c", "    <!-- a -->", "```\n<!-- a -->\n```",
                     "- <!-- a -->", "- a\n  <!-- b -->\n  c", "- [ ] <!-- a -->", "> <!-- a -->", "> > a\n    <!-- b -->\n> > c",
                     "| a <!-- b --> |\n|---|", "# a <!-- b --> c", "# a<!-- b -->", "# a \\<!-- b -->", "# a <!-- b --\\>",
                     "# `a <!-- b` -->", "# [a <!-- b](c) -->", "# <https://a.b/ <!-- c> -->", "# a <!-- b <!-- c -->", "# a <!-- b"] {
            let html = try await render(text)
            // With "<?--", these are no comments, but otherwise read in the same way.
            let similar = try await render(text.replacingOccurrences(of: "<!--", with: "<?--"))
            XCTAssertEqual(html, similar?.replacingOccurrences(of: "&lt;?--", with: "&lt;!--"), text)
            XCTAssertTrue(html?.contains("&lt;!--") == true, html ?? "nil")
        }
    }

    /// Counts the characters that are looked at, because a slow computer must not fail the test.
    func testManyUnfinishedCommentsAreFast() async throws {
        for end in ["", "--> b"] {
            let looked = try await evaluate("""
                { const original = String.prototype.indexOf; let looked = 0;
                  String.prototype.indexOf = function (text, from = 0) {
                    const at = original.call(this, text, from);
                    if (text === '-->') looked += (at < 0 ? this.length : at) - from;
                    return at;
                  };
                  const text = '<!-- hidden -->\\n' + '<!-- a\\n\\n'.repeat(1000) + \(try json(end));
                  window.render(text);
                  String.prototype.indexOf = original;
                  document.getElementById('content').textContent.includes('hidden') ? 'shown' : looked / text.length; }
                """) as? Double
            XCTAssertLessThan(try XCTUnwrap(looked), 3, end)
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
