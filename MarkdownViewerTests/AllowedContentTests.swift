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

    /// The folder is one of the system's because WebKit does not let the page read ordinary ones.
    func testImageNextToTheDocumentIsShown() async throws {
        let page = PageHost(markdown: "![a](DefaultDesktop.heic)",
                            baseDirectory: URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true))
        try await page.wait(until: "document.querySelector('#content img')?.naturalWidth > 0")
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

    func testLocalStylesheetAndFontInADiagramLoad() async throws {
        for start in ["file://", ""] {
            let styled = PageHost(markdown: stylesheetDiagram("\(start)/usr/share/misc/mandoc.css"))
            try await styled.wait(until: "getComputedStyle(document.documentElement).maxWidth !== 'none'")
            let lettered = PageHost(markdown: fontDiagram("\(start)/System/Library/Fonts/Monaco.ttf"))
            try await lettered.wait(until: fontLoaded)
        }
    }

    func testSoundInADiagramLoads() async throws {
        // The header of a WAV file, and one second of silence.
        let sound = try XCTUnwrap(Data(base64Encoded: "UklGRmQfAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YUAfAAA=")) + Data(repeating: 128, count: 8000)
        let server = try await LocalServer(["/a.wav": ("audio/wav", sound)])
        defer { server.stop() }
        for address in ["http://\(server.host)/a.wav", "data:audio/wav;base64,\(sound.base64EncodedString())"] {
            let page = PageHost(markdown: soundDiagram(address))
            try await page.wait(until: "document.querySelector('#content .mermaid audio')?.duration === 1")
        }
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

    private func soundDiagram(_ address: String) -> String {
        """
        ```mermaid
        graph TD
            A["<audio src='\(address)' controls></audio>"] --> B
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

    private func image() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
}
