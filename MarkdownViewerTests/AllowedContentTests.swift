import XCTest

/// What the content security policy must not take away from documents: images, and what diagrams bring along.
@MainActor
final class AllowedContentTests: XCTestCase {
    func testValidImagesAreShown() async throws {
        let server = try await LocalServer(["/a.png": ("image/png", try image())])
        defer { server.stop() }
        for source in ["http://\(server.host)/a.png", "data:image/png;base64,\(try image().base64EncodedString())"] {
            let page = PageHost(markdown: "![a](\(source))")
            try await page.wait(until: "document.querySelector('#content img')?.naturalWidth === 7")
        }
    }

    func testSecureImagesAreRequested() async throws {
        try await assertRequested("![a](https://HOST/a.png)")
    }

    func testImageNextToTheDocumentIsNotBlocked() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("images \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try image().write(to: folder.appendingPathComponent("a.png"))
        let page = try await PageHost.recordingBlocked(baseDirectory: folder)
        page.update(markdown: "![a](a.png)", baseDirectory: folder)
        try await page.wait(until: "document.querySelector('#content img')?.complete")
        try await page.settle()
        let blocked = try await page.blocked
        XCTAssertEqual(blocked, [])
    }

    func testStylesheetInADiagramApplies() async throws {
        let server = try await LocalServer(["/a.css": ("text/css", Data("#content { outline: 5px solid red }".utf8))])
        defer { server.stop() }
        for address in ["http://\(server.host)/a.css", "data:text/css,article{outline:5px%20solid%20red}"] {
            let page = PageHost(markdown: stylesheetDiagram(address))
            try await page.wait(until: "getComputedStyle(document.getElementById('content')).outlineWidth === '5px'")
        }
    }

    func testFontInADiagramLoads() async throws {
        let font = try Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Monaco.ttf"))
        let server = try await LocalServer(["/a.ttf": ("font/ttf", font)])
        defer { server.stop() }
        for address in ["http://\(server.host)/a.ttf", "data:font/ttf;base64,\(font.base64EncodedString())"] {
            let page = PageHost(markdown: fontDiagram(address))
            try await page.wait(until: fontLoaded)
        }
    }

    /// WebKit lets the page read files that come with the system.
    func testLocalStylesheetAndFontInADiagramLoad() async throws {
        for start in ["file://", ""] {
            let styled = PageHost(markdown: stylesheetDiagram("\(start)/usr/share/misc/mandoc.css"))
            try await styled.wait(until: "getComputedStyle(document.documentElement).maxWidth !== 'none'")
            let lettered = PageHost(markdown: fontDiagram("\(start)/System/Library/Fonts/Monaco.ttf"))
            try await lettered.wait(until: fontLoaded)
        }
    }

    func testSecureStylesheetsAndFontsInDiagramsAreRequested() async throws {
        try await assertRequested(stylesheetDiagram("https://HOST/a.css"))
        try await assertRequested(fontDiagram("https://HOST/a.woff2"))
    }

    func testMediaInDiagramsIsRequested() async throws {
        for scheme in ["http", "https"] { try await assertRequested(videoDiagram("\(scheme)://HOST/a.mp4")) }
    }

    func testEmbeddedMediaInADiagramIsNotBlocked() async throws {
        let page = try await PageHost.recordingBlocked()
        page.update(markdown: videoDiagram("data:video/mp4,broken"))
        try await page.wait(until: "(v => v && v.networkState === v.NETWORK_NO_SOURCE)(document.querySelector('#content .mermaid video'))")
        try await page.settle()
        let blocked = try await page.blocked
        XCTAssertEqual(blocked, [])
    }

    private let fontLoaded = "[...document.fonts].some(f => f.family === 'Custom' && f.status === 'loaded')"

    /// `@import` only works at the start of a stylesheet, where Mermaid never puts `themeCSS`, so this uses a label.
    private func stylesheetDiagram(_ address: String) -> String {
        """
        ```mermaid
        sequenceDiagram
            participant A as Alice<style>@import "\(address)"</style> $$x$$
            A->>A: hello
        ```
        """
    }

    private func videoDiagram(_ address: String) -> String {
        """
        ```mermaid
        graph TD
            A["<video src='\(address)' controls></video>"] --> B
        ```
        """
    }

    private func fontDiagram(_ address: String) -> String {
        """
        ```mermaid
        ---
        config:
          themeCSS: '@font-face { font-family: Custom; src: url("\(address)") } .node * { font-family: Custom !important }'
        ---
        graph TD
            A[One] --> B[Two]
        ```
        """
    }

    /// Checks that a document may ask for what is at HOST. Whether an answer comes back is not up to the policy.
    private func assertRequested(_ markdown: String, line: UInt = #line) async throws {
        let server = try await LocalServer()
        defer { server.stop() }
        let page = try await PageHost.recordingBlocked()
        page.update(markdown: markdown.replacingOccurrences(of: "HOST", with: server.host))
        try await server.waitForRequest(line: line)
        let blocked = try await page.blocked
        XCTAssertEqual(blocked, [], line: line)
    }

    private func image() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
}
