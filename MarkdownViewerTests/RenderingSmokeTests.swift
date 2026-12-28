import XCTest

@MainActor
final class RenderingSmokeTests: XCTestCase {
    func testRendersMarkdownWithTheBundledTemplate() async throws {
        let page = PageHost(markdown: "# Title\n\nSome **bold** text.")
        try await page.wait(until: "document.querySelector('#content h1')")
        let heading = try await page.evaluate("document.querySelector('#content h1').textContent") as? String
        let bold = try await page.evaluate("document.querySelector('#content strong').textContent") as? String
        XCTAssertEqual(heading, "Title")
        XCTAssertEqual(bold, "bold")
        // The page also works without the script that adds this, so nothing else would notice if it did not run.
        let id = try await page.evaluate("document.querySelector('#content h1').id") as? String
        XCTAssertEqual(id, "title")
    }

    func testUpdatedMarkdownReplacesThePage() async throws {
        let page = PageHost(markdown: "# Before")
        try await page.wait(until: "document.querySelector('#content h1')?.textContent === 'Before'")
        page.update(markdown: "# After")
        try await page.wait(until: "document.querySelector('#content h1')?.textContent === 'After'")
    }

    func testReloadToADifferentSpellingOfTheSameCharactersReplacesThePage() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: file) }
        let document = MarkdownDocument()
        document.text = "caf\u{E9}"
        let page = PageHost(ContentView(document: document, fileURL: nil))
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'caf\\u00e9'")
        try Data("cafe\u{301}".utf8).write(to: file)
        document.reload(from: file)
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'cafe\\u0301'")
    }

    func testAnimationFramesRunInTheHiddenWindow() async throws {
        let page = PageHost(markdown: "text")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.evaluate("requestAnimationFrame(() => { window.__frame = true }); 0")
        try await page.wait(until: "window.__frame")
    }
}
