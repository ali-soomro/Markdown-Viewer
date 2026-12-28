import XCTest

/// Raw HTML is shown as text, but a comment at the end of a heading is hidden.
@MainActor
final class CommentTests: XCTestCase {
    func testACommentAtTheEndOfAHeadingIsHidden() async throws {
        let title = #"<h2 id="a-b" tabindex="-1">A <code>b</code></h2>"#
        for (markdown, expected) in [("## A `b`  <!-- omit in toc -->", title),
                                     ("## A `b`\t<!---->", title),
                                     ("## A `b` <!-- c, d: \"e\" -- f_g* --> ##", title),
                                     ("A `b` <!-- c -->\n---", title),
                                     ("> ## A `b` <!-- c -->", "<blockquote>\n\(title)\n</blockquote>"),
                                     ("- ## A `b` <!-- c -->", "<ul>\n<li>\n\(title)\n</li>\n</ul>"),
                                     ("## *A b <!-- c* -->", #"<h2 id="a-b" tabindex="-1">*A b</h2>"#),
                                     ("## A b\u{A0} <!-- c -->", #"<h2 id="a-b" tabindex="-1">A b&nbsp;</h2>"#),
                                     ("## <!-- c -->", #"<h2 id="" tabindex="-1"></h2>"#)] {
            let html = try await render(markdown)
            XCTAssertEqual(html, expected, markdown)
        }
    }

    func testOtherCommentsStayAsText() async throws {
        for text in ["<!-- a -->", "a <!-- b -->", "- <!-- a -->", "| a <!-- b --> |\n|---|", "```\n# a <!-- b -->\n```",
                     "# a <!-- b --> c", "# a<!-- b -->", "# a\u{A0}<!-- b -->", "# a \\<!-- b -->", "# a <!-- b --\\>", "# a <!-->",
                     "# `a <!-- b` -->", "# [a <!-- b](c) -->", "# <https://a.b/ <!-- c> -->", "# a <!-- b <!-- c -->",
                     "# `<!-- a -->` <!-- b -->", "# a <!-- b", "# a -->", "a <!-- b\nc -->\n===", "a\n<!-- b -->\n===", "a\n <!-- b -->\n===", "a\nb <!-- c -->\n===",
                     "# a <!-- b\u{2028}c -->", "# a <!-- b\u{2029}c -->"] {
            let html = try await render(text)
            // With "<?--", these are no comments, but otherwise read in the same way.
            let similar = try await render(text.replacingOccurrences(of: "<!--", with: "<?--"))
            XCTAssertEqual(html, similar?.replacingOccurrences(of: "&lt;?--", with: "&lt;!--"), text)
            XCTAssertTrue(html?.contains("--&gt;") == true || html?.contains("&lt;!--") == true, html ?? "nil")
        }
    }

    private var page: PageHost?

    /// Renders and reads in one step, so that nothing can change the page in between.
    private func render(_ markdown: String) async throws -> String? {
        if page == nil {
            page = PageHost(markdown: "ready")
            try await page?.wait(until: "document.readyState === 'complete' && document.querySelector('#content p')", timeout: 30)
        }
        let json = String(decoding: try JSONEncoder().encode(markdown), as: UTF8.self)
        return try await page?.evaluate("window.render(\(json)); document.getElementById('content').innerHTML.trim()") as? String
    }
}
