import WebKit
import XCTest

/// Fenced and indented code blocks must have the same layout, with both highlight themes.
@MainActor
final class CodeBlockLayoutTests: XCTestCase {
    /// Distance from the edge of the block to its text, and the height of the block.
    private let layout = """
        Array.from(document.querySelectorAll('#content pre'), pre => {
          const text = document.createRange();
          text.selectNodeContents(pre.querySelector('code'));
          const box = pre.getBoundingClientRect(), textBox = text.getBoundingClientRect();
          return [textBox.left - box.left, textBox.top - box.top, box.height];
        })
        """

    func testFencedBlocksHaveTheSameInsetAndHeightAsIndentedOnes() async throws {
        let markdown = "    let a = 1\n\nPlain:\n\n```\nlet a = 1\n```\n\nSwift:\n\n```swift\nlet a = 1\n```\n"
        for page in try await pagesWithBothThemes(markdown: markdown) {
            let result = try await page.evaluate(layout) as? [[Double]]
            let blocks = try XCTUnwrap(result)
            XCTAssertEqual(blocks.count, 3)
            for fenced in blocks.dropFirst() {
                for (value, expected) in zip(fenced, blocks[0]) {
                    XCTAssertEqual(value, expected, accuracy: 0.5, "\(blocks)")
                }
            }
        }
    }

    func testLongLinesScrollUpToTheEdgeOfTheBlock() async throws {
        for page in try await pagesWithBothThemes(markdown: "```\n\(String(repeating: "long ", count: 200))\n```\n") {
            let scrolled = try await page.evaluate("""
                Array.from(document.querySelectorAll('#content pre, #content pre code'), element => {
                  element.scrollLeft = 50;
                  return element.scrollLeft;
                })
                """) as? [Double]
            XCTAssertEqual(scrolled, [50, 0], "The block itself should scroll, not the code inside its padding")
        }
    }

    func testLongLinesHaveTheSameSpaceAtTheEndAsInIndentedBlocks() async throws {
        let line = "let a = \"" + String(repeating: "long ", count: 200) + "\""
        let markdown = "    \(line)\n\nPlain:\n\n```\n\(line)\n```\n\nSwift:\n\n```swift\n\(line)\n```\n"
        for page in try await pagesWithBothThemes(markdown: markdown) {
            let widths = try await page.evaluate("Array.from(document.querySelectorAll('#content pre'), pre => pre.scrollWidth)") as? [Double]
            let indented = try XCTUnwrap(widths?.first)
            XCTAssertGreaterThan(indented, 1000)
            XCTAssertEqual(widths, [indented, indented, indented])
        }
    }

    /// One page in light and one in dark mode. The themes are separate files, recognised here by their text colour.
    private func pagesWithBothThemes(markdown: String) async throws -> [PageHost] {
        let textColours: KeyValuePairs = [NSAppearance.Name.aqua: "rgb(36, 41, 46)", .darkAqua: "rgb(201, 209, 217)"]
        var pages: [PageHost] = []
        for (appearance, textColour) in textColours {
            let page = PageHost(markdown: markdown)
            try page.webView.appearance = NSAppearance(named: appearance)
            try await page.wait(until: "getComputedStyle(document.querySelector('#content code.hljs')).color === '\(textColour)'")
            pages.append(page)
        }
        return pages
    }
}
