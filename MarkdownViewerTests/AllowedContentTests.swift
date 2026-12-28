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
            participant A as Alice<style>@import "data:text/css,.actor{outline:5px%20solid%20red}"</style> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "(actor => actor && getComputedStyle(actor).outlineWidth === '5px')(document.querySelector('#content .mermaid svg .actor'))")
    }

    func testFontInADiagramAppliesToItsLabels() async throws {
        let page = PageHost(markdown: """
        ```mermaid
        ---
        config:
          themeCSS: '@font-face { font-family: Boxes; src: url("data:font/ttf;base64,\(boxesFont)") } .node * { font: 16px Boxes !important }'
        ---
        graph TD
            A[One] --> B[Two]
        ```
        """)
        // Each letter is twice as wide as high in this font, and in no other.
        try await page.wait(until: """
        (label => { const text = document.createRange(); if (label) text.selectNodeContents(label);
          return label && Math.round(text.getBoundingClientRect().width) === 96; })(document.querySelector('#content .nodeLabel p'))
        """)
    }

    /// Nothing answers at these addresses. The policy decides before that, and addresses that it does not
    /// allow show that it was asked about everything.
    func testImagesStylesAndFontsFromTheWebAreNotBlocked() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        document.getElementById('content').innerHTML = ['http', 'https', 'x-other'].map(scheme => {
          const start = scheme + '://127.0.0.1:9/a';
          return `<img src="${start}.png"><style>@import "${start}.css";</style>
            <style>@font-face { font-family: ${scheme}; src: url(${start}.ttf) } .${scheme} { font-family: ${scheme} }</style><b class="${scheme}">text</b>`;
        }).join(''); 0
        """)
        for kind in ["img", "style", "font"] {
            try await page.wait(until: "window.__blocked.some(b => b.startsWith('\(kind)-src') && b.includes('x-other:'))", timeout: 20)
        }
        let blocked = try await page.evaluate("window.__blocked.filter(b => !b.includes('x-other:'))") as? [String]
        XCTAssertEqual(blocked, [])
    }

    /// Made for this test: a TrueType font in which every letter is the same wide box.
    private let boxesFont =
        "AAEAAAAKAIAAAwAgT1MvMldEWysAAACsAAAAYGNtYXAAbQE+AAABDAAAAKBnbHlmBCILLAAAAawAAAAkaGVhZGYeRAUAAAHQAAAANmhoZWEKKg" +
        "cLAAACCAAAACRobXR4D6AAAAAAAiwAAAAIbG9jYQASAAAAAAI0AAAABm1heHAABAAFAAACPAAAACBuYW1lBPcUyQAAAlwAAABicG9zdAADAAAA" +
        "AALAAAAAIAADB9ABkAAFAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAABOT05FAEAAQQB6AyD/OAAAAy" +
        "AAyAAAAAEAAAAAAfQDIAAAACAAAQAAAAEAAwABAAAADAAEAJQAAAAEAAQAAQAAAHr//wAAAEH//wAAAAEABAAAAAEAAQABAAEAAQABAAEAAQAB" +
        "AAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQ" +
        "ABAAEAAQABAAEAAQABAAEAAQAAAAAHCAMgAAMAAAEBAQEAAAcIAAD4+AAAAAADIAAAAAAAAQAAAAEAAOQBCSNfDzz1AAMD6AAAAAAAAAAAAAAA" +
        "AAAAAAAAAAAABwgDIAAAAAgAAgAAAAAAAAABAAADIP84AAAH0AAAAAAHCAABAAAAAAAAAAAAAAAAAAAAAgfQAAAH0AAAAAAAAAASAAAAAQAAAA" +
        "IABAABAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAQANgADAAEECQABAAoAAAADAAEECQACAA4ACgADAAEECQAEAAoAGAADAAEECQAGAAoAIgBC" +
        "AG8AeABlAHMAUgBlAGcAdQBsAGEAcgBCAG8AeABlAHMAQgBvAHgAZQBzAAAAAwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="

    private func image() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
}
