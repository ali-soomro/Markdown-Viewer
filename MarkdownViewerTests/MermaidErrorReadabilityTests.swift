import WebKit
import XCTest

/// The inline error for an invalid diagram must be easy to read and point at the right character.
@MainActor
final class MermaidErrorReadabilityTests: XCTestCase {
    func testErrorIsReadableInTheDangerColourOfTheThemeInDarkMode() async throws {
        try await assertErrorIsReadableInTheDangerColour(appearance: .darkAqua, mediaQuery: "(prefers-color-scheme: dark)",
                                                         dangerColour: "rgb(248, 81, 73)")
    }

    func testErrorIsReadableInTheDangerColourOfTheThemeInLightMode() async throws {
        try await assertErrorIsReadableInTheDangerColour(appearance: .aqua, mediaQuery: "(prefers-color-scheme: light)",
                                                         dangerColour: "rgb(209, 36, 47)")
    }

    func testCaretIsBelowTheFaultyCharacter() async throws {
        try await assertCaretIsBelowTheFaultyBracket(in: "graph TD\n  A --> ) and more\n")
    }

    func testCaretIsBelowTheFaultyCharacterAfterTabs() async throws {
        try await assertCaretIsBelowTheFaultyBracket(in: "graph TD\n\tA -->\t\t) and more\n")
    }

    /// The parser draws a "----^" line under the faulty one.
    private func assertCaretIsBelowTheFaultyBracket(in diagram: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let page = try await brokenDiagram(diagram)
        let result = try await page.evaluate("""
            [')', '^'].map(character => {
              const text = document.querySelector('#content .mermaid pre').firstChild;
              const range = document.createRange();
              range.setStart(text, text.data.indexOf(character));
              range.setEnd(text, range.startOffset + 1);
              const box = range.getBoundingClientRect();
              return [box.left, box.top];
            })
            """) as? [[Double]]
        let boxes = try XCTUnwrap(result)
        XCTAssertEqual(boxes[0][0], boxes[1][0], accuracy: 0.5, file: file, line: line)
        XCTAssertLessThan(boxes[0][1], boxes[1][1], file: file, line: line)
    }

    private func brokenDiagram(_ diagram: String = "graph TD\n  A[Open --> B\n") async throws -> PageHost {
        let page = PageHost(markdown: "```mermaid\n\(diagram)```\n")
        try await page.wait(until: "document.querySelector('#content .mermaid pre')")
        return page
    }

    private func assertErrorIsReadableInTheDangerColour(appearance: NSAppearance.Name, mediaQuery: String, dangerColour: String,
                                                        file: StaticString = #filePath, line: UInt = #line) async throws {
        let page = try await brokenDiagram()
        try page.webView.appearance = NSAppearance(named: appearance)
        try await page.wait(until: "matchMedia('\(mediaQuery)').matches && document.querySelector('#content .mermaid pre')")
        // WCAG contrast ratio between the error text and the box it is in.
        let contrast = try await page.evaluate("""
            (() => {
              const style = getComputedStyle(document.querySelector('#content .mermaid pre'));
              const luminance = color => {
                const [r, g, b] = color.match(/[\\d.]+/g).map(Number)
                  .map(v => v / 255).map(v => v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
                return 0.2126 * r + 0.7152 * g + 0.0722 * b;
              };
              const [low, high] = [luminance(style.color), luminance(style.backgroundColor)].sort((a, b) => a - b);
              return (high + 0.05) / (low + 0.05);
            })()
            """) as? Double
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrast), 4.5, file: file, line: line)

        let textColour = "getComputedStyle(document.querySelector('#content .mermaid pre')).color"
        let colour = try await page.evaluate(textColour) as? String
        XCTAssertEqual(colour, dangerColour, file: file, line: line)
        // The colour comes from the theme, so it changes with the theme.
        let changed = try await page.evaluate("document.body.style.setProperty('--fgColor-danger', 'rgb(1, 2, 3)'); \(textColour)") as? String
        XCTAssertEqual(changed, "rgb(1, 2, 3)", file: file, line: line)
    }
}
