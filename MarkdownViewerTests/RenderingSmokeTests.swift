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
        let document = MarkdownDocument()
        document.text = "caf\u{E9}"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("caf\u{E9}".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let watcher = FileWatcher(), isRead = expectation(description: "The file was read and compared with the shown text")
        isRead.assertForOverFulfill = false
        let isSame = watcher.steps.isSame
        watcher.steps.isSame = { new, shown in
            isRead.fulfill()
            return isSame(new, shown)
        }
        let page = PageHost(ContentView(document: document, fileURL: file, watcher: watcher))
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'caf\\u00e9'")
        await fulfillment(of: [isRead], timeout: 20)
        try Data("cafe\u{301}".utf8).write(to: file)
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'cafe\\u0301'", timeout: 20)
    }

    func testAnimationFramesRunInTheHiddenWindow() async throws {
        let page = PageHost(markdown: "text")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.evaluate("requestAnimationFrame(() => { window.__frame = true }); 0")
        try await page.wait(until: "window.__frame")
    }
}
