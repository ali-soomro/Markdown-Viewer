import XCTest

/// HTML comments are hidden, but other HTML is still shown as text.
@MainActor
final class CommentTests: XCTestCase {
    func testCompleteCommentsAreHidden() async throws {
        let shown = try await blocks(in: """
            # Title <!-- omit in toc -->

            Before <!-- one --> between <!-- two
            lines --> after<!--> and <!-- a -- b ---> <!-- *all* `kinds` [of](text) <!-- -->

            <!-- alone --><!-- next -->

            - item <!-- note -->

            | <!-- cell --> a |
            |---|
            """)
        XCTAssertEqual(shown, ["H1:Title", "P:Before between after and", "P:", "LI:item", "TH:a"])
    }

    func testOtherTextStays() async throws {
        let shown = try await blocks(in: """
            `<!-- code -->` \\<!-- escaped --> <b>tag</b> <!-- unfinished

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

    /// Comments are removed from the finished text, so they change nothing else. If a part of one was read as something
    /// else, all comments stay, because it is not clear any more what belongs to them.
    func testLinksAndImagesAreReadAsBefore() async throws {
        for (markdown, expected) in [("http://a.com/(<!--b-->) <!-- c -->", #"<a href="http://a.com/(%3C!--b--%3E)">http://a.com/(<!--b-->)</a>"#),
                                     ("[a <!-- b -->](c.md) <!-- d --> e", #"<a href="c.md">a <!-- b --></a>  e"#),
                                     ("![a <!-- b](c.png) d --> e", #"<img src="c.png" alt="a <!-- b"> d --> e"#),
                                     ("a <!-- b *c --> d* e <!-- f --> g", "a <!-- b <em>c --> d</em> e  g"),
                                     ("a <!-- b `c --> d` e <!-- f --> g", "a <!-- b <code>c --> d</code> e <!-- f --> g"),
                                     (#"a <!-- b \--> c <!-- d --> e"#, "a <!-- b --> c <!-- d --> e")] {
            let html = try await paragraph(markdown)?.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            XCTAssertEqual(html, expected, markdown)
        }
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
