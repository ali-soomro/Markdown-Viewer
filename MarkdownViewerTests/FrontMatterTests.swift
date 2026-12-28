import XCTest

/// YAML at the very start of a file is shown as code.
@MainActor
final class FrontMatterTests: XCTestCase {
    func testFrontMatterIsShownAsCode() async throws {
        for body in ["title: Hello",
                     "title:\tHello",
                     "title:\n- a\n\n# comment\ntext: b",
                     "title: Hello\n--- \nauthor: Ada",
                     "# Two comments\n# as in: Jekyll's template\n \t\n\nlayout: home",
                     "# comment\(String(repeating: "\n", count: 100_000))title: Hello",
                     "title: \(String(repeating: "😀", count: 100_000))",
                     "date created: 2024-01-01",
                     "作者\u{2028}a: me"] {
            let shown = try await renderBlocks("---\n\(body)\n---\n# Title\n\n---\n")
            XCTAssertEqual(shown, "PRE: \(body)\n|H1: Title|HR: ")
        }
        let onlyFrontMatter = try await renderBlocks("---\r\ntitle: Hello\r\n---")
        XCTAssertEqual(onlyFrontMatter, "PRE: title: Hello\n")
    }

    func testOtherTextAfterARuleIsNotFrontMatter() async throws {
        for text in ["---\n\nNote: text\n---",
                     "---\n \t\nNote: text\n---",
                     "---\nNote: text\n...",
                     "---\nNote: text\n...\n\n# Title\n---\nText",
                     "---\nNote: text\n... # end\n\n# Title\n---\nText",
                     "---\nNote: text\n...continued\n---",
                     "---\n\"title\": Hello\n---",
                     "---\n  # Comment\ntitle: Hello\n---",
                     "---\nNote: text\n\n---\n\nText\n---",
                     "---\nNote: text\n \n---",
                     "--- \nNote: text\n---",
                     "\u{FEFF}---\ntitle: Hello\n---\n\n---",
                     "---\nText\nNote: text\n---",
                     "---\n# Title: text\nText\n---",
                     "---\n# Comment\n  title: Hello\n---",
                     "---\nhttps://example.com\n---",
                     "---\ntitle:\u{A0}Hello\n---",
                     "---\ntitle: Hello\n\nText",
                     "---\n---\ntitle: Hello\n---",
                     "Text\n\n---\ntitle: Hello\n---",
                     "> ---\n> title: Hello\n> ---"] {
            let html = try await render(text)
            // Nothing is front matter after a blank line, so this is what Markdown makes of the text.
            let usual = try await render("\n" + text)
            XCTAssertEqual(html, usual)
            XCTAssertTrue(html?.contains("<hr>") == true && html?.contains("<pre") == false, html ?? "nil")
        }
    }

    private var page: PageHost?

    /// The HTML of the page without empty lines outside code, which do not show.
    private func render(_ markdown: String) async throws -> String? {
        try await render(markdown, reading: #"content.innerHTML.trim().replace(/(<pre[^]*?<\/pre>)|\n+/g, (_, code) => code || '\n')"#)
    }

    /// The tag and exact text of each block.
    private func renderBlocks(_ markdown: String) async throws -> String? {
        try await render(markdown, reading: """
            Array.from(content.children, block => {
              const code = block.querySelector('code');
              return block.tagName + (code?.querySelector('span') ? ' with colors' : '') + ': ' + block.textContent;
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
