import WebKit
import XCTest

/// The page around the text column must have the same background as the column itself.
@MainActor
final class PageBackgroundTests: XCTestCase {
    func testDarkPageIsDarkAroundTheText() async throws {
        let background = try await backgrounds(appearance: .darkAqua, mediaQuery: "(prefers-color-scheme: dark)")
        XCTAssertEqual(background.column, "rgb(13, 17, 23)")
        XCTAssertEqual(background.page, background.column)
    }

    func testLightPageIsWhiteAroundTheText() async throws {
        let background = try await backgrounds(appearance: .aqua, mediaQuery: "(prefers-color-scheme: light)")
        XCTAssertEqual(background.column, "rgb(255, 255, 255)")
        XCTAssertEqual(background.page, background.column)
    }

    private func backgrounds(appearance: NSAppearance.Name, mediaQuery: String) async throws -> (page: String?, column: String?) {
        let page = PageHost(markdown: "Short document")
        try page.webView.appearance = NSAppearance(named: appearance)
        try await page.wait(until: "matchMedia('\(mediaQuery)').matches && document.querySelector('#content p')")
        // The page must not depend on this variable: github-markdown.css does not define it for <html>.
        try await page.evaluate("document.documentElement.style.setProperty('--color-canvas-default', 'rgb(1, 2, 3)')")
        return (try await page.evaluate("getComputedStyle(document.documentElement).backgroundColor") as? String,
                try await page.evaluate("getComputedStyle(document.body).backgroundColor") as? String)
    }
}
