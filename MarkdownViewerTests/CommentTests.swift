import XCTest

/// HTML comments are hidden, but other HTML is still shown as text.
@MainActor
final class CommentTests: XCTestCase {
    func testCompleteCommentsAreHidden() async throws {
        let shown = try await blocks(in: """
            # Title <!-- omit in toc -->

            Before <!-- one --> between <!-- two
            lines --> after <!--> and <!-- a -- b ---> <!--note@example.com> -->

            <!-- alone -->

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

    func testTextAroundACommentDoesNotBecomeAWebAddress() async throws {
        let html = try await paragraph("https<!-- a -->://example.com")
        XCTAssertEqual(html, "https://example.com")
    }

    /// In brackets, "<" could be part of an address. A comment must win in every place where Markdown looks for addresses.
    func testAWebAddressEndsBeforeAComment() async throws {
        let link = #"<a href="http://a.com/">http://a.com/</a>("#
        for (markdown, expected) in [("http://a.com/(<!--b) c --> d", "\(link) d"),
                                     ("http://a.com/(<!--b)", "\(link)&lt;!--b)"),
                                     ("http://a.com/(<b)", #"<a href="http://a.com/(%3Cb)">http://a.com/(&lt;b)</a>"#),
                                     ("www.a.com/(<!--b-->)", #"<a href="http://www.a.com/">www.a.com/</a>()"#),
                                     ("![http://a.com/(<!--b)](c.png) --> d", "![\(link) d"),
                                     (#"http[http://a.com/(<!--b) c](d "e -->") f"#, #"http[\#(link)") f"#)] {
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
        return try await page.evaluate("document.querySelector('#content p').innerHTML") as? String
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
