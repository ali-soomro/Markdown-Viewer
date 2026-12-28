import CoreText
import XCTest

/// Images, and the styles that diagrams bring along, still work. ScriptInjectionTests checks where they may come from.
@MainActor
final class AllowedContentTests: XCTestCase {
    func testImageIsShown() async throws {
        let page = PageHost(markdown: "![a](data:image/png;base64,\(try image().base64EncodedString()))")
        try await page.wait(until: "document.querySelector('#content img')?.naturalWidth === 7")
    }

    /// `@import` only works at the start of a stylesheet, where Mermaid never puts `themeCSS`, so this uses a label.
    func testStylesheetInADiagramApplies() async throws {
        let page = PageHost(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<style>@import "data:text/css,article{outline:5px%20solid%20red}"</style> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "getComputedStyle(document.getElementById('content')).outlineWidth === '5px'")
    }

    func testFontInADiagramAppliesToItsLabels() async throws {
        // Any font that has the letters will do.
        let files = CTFontManagerCopyAvailableFontURLs() as? [URL] ?? []
        let font = try XCTUnwrap(files.lazy.filter { $0.pathExtension == "ttf" }.compactMap { try? Data(contentsOf: $0) }.first { data in
            guard let font = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { return false }
            let letters = Array("OneTwo".utf16)
            var glyphs = [CGGlyph](repeating: 0, count: letters.count)
            return CTFontGetGlyphsForCharacters(CTFontCreateWithFontDescriptor(font, 12, nil), letters, &glyphs, letters.count)
        })
        let page = PageHost(markdown: """
        ```mermaid
        ---
        config:
          themeCSS: '@font-face { font-family: Custom; src: url("data:font/ttf;base64,\(font.base64EncodedString())") } .node * { font-family: Custom !important }'
        ---
        graph TD
            A[One] --> B[Two]
        ```
        """)
        try await page.wait(until: "Array.from(document.fonts).some(f => f.family === 'Custom' && f.status === 'loaded')")
        let used = try await page.evaluate("getComputedStyle(document.querySelector('#content .nodeLabel p')).fontFamily") as? String
        XCTAssertEqual(used, "Custom")
    }

    private func image() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
}
