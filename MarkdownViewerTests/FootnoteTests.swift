import XCTest

/// Footnotes are not supported, and must not turn into links.
@MainActor
final class FootnoteTests: XCTestCase {
    func testAFootnoteIsTextAndNotALink() async throws {
        let html = try await render("""
            Claim[^1][^2] and [link][ref].

            [^1]: Source
            [ref]: page.md
            [^2]: https://example.com "Title"

            [ ^1]: other.md

            - [^3]: One
              [^4]: Two

            > [
            > ^5]: Three

            Claim[^5] and [ref].

            [ref]: second.md
            """)
        XCTAssertEqual(html, """
            <p>Claim[^1][^2] and <a href="page.md">link</a>.</p>
            <p>[^1]: Source</p>
            <p>[^2]: <a href="https://example.com">https://example.com</a> "Title"</p>
            <p>[ ^1]: other.md</p>
            <ul>
            <li>[^3]: One
            [^4]: Two
            </li>
            </ul>
            <blockquote>
            <p>[
            ^5]: Three</p>
            </blockquote>
            <p>Claim[^5] and <a href="page.md">ref</a>.</p>
            """)
    }

    /// Markdown-it reads "[a][b]" in another way as soon as there is a list of link definitions, even an empty one.
    func testADocumentWithoutDefinitionsIsReadAsBefore() async throws {
        let html = try await render("[`code`][text `]")
        XCTAssertEqual(html, "<p>[<code>code</code>][text `]</p>")
        let withFootnote = try await render("Claim[^1]\n\n[^1]: Source\n\n[`code`][text `]")
        XCTAssertEqual(withFootnote, "<p>Claim[^1]</p>\n<p>[^1]: Source</p>\n<p>[<code>code</code>][text `]</p>")
    }

    func testAFootnoteOfSeveralLinesIsOneParagraph() async throws {
        let html = try await render("[ref]\n\n[^1]: Source \"first\n[ref]: other.md\nlast\"\n    code\n\n[ref]: page.md")
        XCTAssertEqual(html, """
            <p><a href="page.md">ref</a></p>
            <p>[^1]: Source "first
            <a href="page.md">ref</a>: other.md
            last"</p>
            <pre><code>code
            </code></pre>
            """)
    }

    private var page: PageHost?

    /// The HTML of the page without empty lines outside code, which do not show.
    private func render(_ markdown: String) async throws -> String? {
        try await render(markdown, reading: #"content.innerHTML.trim().replace(/(<pre[^]*?<\/pre>)|\n+/g, (_, code) => code || '\n')"#)
    }

    /// The tag, code classes and exact text of each block.
    private func renderBlocks(_ markdown: String) async throws -> String? {
        try await render(markdown, reading: """
            Array.from(content.children, block => {
              const code = block.querySelector('code');
              return block.tagName + (code ? ' ' + code.className : '') + ': ' + block.textContent;
            }).join('|')
            """)
    }

    /// Renders and reads in one step, so that nothing can change the page in between.
    private func render(_ markdown: String, reading result: String) async throws -> String? {
        if page == nil {
            page = PageHost(markdown: "ready")
            try await page?.wait(until: "document.readyState === 'complete' && document.querySelector('#content p')", timeout: 30)
        }
        return try await page?.evaluate("window.render(\(try json(markdown))); \(result)") as? String
    }

    private func json(_ text: String) throws -> String {
        String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
    }
}
