import XCTest

/// HTML comments are hidden, but other HTML is still shown as text.
@MainActor
final class CommentTests: XCTestCase {
    func testCompleteCommentsAreHidden() async throws {
        let shown = try await blocks(in: """
            # Title <!-- omit in toc -->

            Before <!-- one --> between <!-- two
            lines --> after <!--> and <!-- a -- b ---> <!--note@example.com> -->

            <!-- alone --><!-- next -->

            - item <!-- note -->

            | <!-- cell --> a |
            |---|
            """)
        XCTAssertEqual(shown, ["H1:Title", "P:Before between after and", "P:", "LI:item", "TH:a"])
    }

    func testOtherTextStays() async throws {
        let shown = try await blocks(in: """
            <!-- hidden -->`<!-- code -->` \\<!-- escaped --> <b>tag</b> <!-- unfinished

            Next -->

            ```
            <!-- code block -->
            ```
            """)
        XCTAssertEqual(shown, ["P:<!-- code --> <!-- escaped --> <b>tag</b> <!-- unfinished", "P:Next -->", "PRE:<!-- code block -->"])
    }

    /// Two spaces at the end of a line would start a new line.
    func testSpacesOnBothSidesAreNotALineBreak() async throws {
        let html = try await paragraph("one <!-- a --> \ntwo")
        XCTAssertEqual(html, "one \ntwo")
    }

    /// Without a space before it, "<!--" can be part of a web address.
    func testOnlyACommentAfterASpaceIsHidden() async throws {
        for (markdown, expected) in [("http://a.com/(<!--b-->) <!-- c -->", #"<a href="http://a.com/(%3C!--b--%3E)">http://a.com/(&lt;!--b--&gt;)</a>"#),
                                     ("http://a.com/(<!-- b -->)", #"<a href="http://a.com/">http://a.com/</a>(&lt;!-- b --&gt;)"#),
                                     ("a<!-- b -->", "a&lt;!-- b --&gt;")] {
            let html = try await paragraph(markdown)
            XCTAssertEqual(html, expected, markdown)
        }
    }

    /// Counts the searches, because a slow computer must not fail the test.
    func testManyUnfinishedCommentsAreSearchedOnce() async throws {
        let page = PageHost(markdown: "ready")
        try await page.wait(until: "document.querySelector('#content p')")
        let searches = try await page.evaluate("""
            { let searches = 0;
              for (const name of ['indexOf', 'lastIndexOf']) {
                const original = String.prototype[name];
                String.prototype[name] = function (text, ...rest) { if (text === '-->') searches++; return original.call(this, text, ...rest); };
              }
              window.render('Text <!-- '.repeat(500));
              searches; }
            """) as? Int
        XCTAssertEqual(searches, 1)
    }

    private func paragraph(_ markdown: String) async throws -> String? {
        let page = PageHost(markdown: markdown)
        try await page.wait(until: "document.querySelector('#content p')")
        return try await page.evaluate("document.querySelector('#content p').innerHTML.trimEnd()") as? String
    }

    /// The kind and text of each block.
    private func blocks(in markdown: String) async throws -> [String]? {
        let page = PageHost(markdown: markdown)
        try await page.wait(until: "document.querySelector('#content > *')")
        return try await page.evaluate("""
            Array.from(document.querySelectorAll('#content :is(h1, p, li, th, pre)'))
              .map(block => block.tagName + ':' + block.textContent.trim().replace(/\\s+/g, ' '))
            """) as? [String]
    }
}
