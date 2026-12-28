import Network
import XCTest

/// Images, and the styles that diagrams bring along, still work. ScriptInjectionTests checks where they may come from.
@MainActor
final class AllowedContentTests: XCTestCase {
    func testImageIsShown() async throws {
        let page = try await PageHost.loaded(markdown: "![a](data:image/png;base64,\(try image().base64EncodedString()))")
        try await page.wait(until: "document.querySelector('#content img')?.naturalWidth === 7")
    }

    /// `@import` only works at the start of a stylesheet, where Mermaid never puts `themeCSS`, so this uses a label.
    func testStylesheetInADiagramApplies() async throws {
        let page = try await PageHost.loaded(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<style>@import "data:text/css,.actor{outline:5px%20solid%20red}"</style> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "(actor => actor && getComputedStyle(actor).outlineWidth === '5px')(document.querySelector('#content .mermaid svg .actor'))")
    }

    func testFontInADiagramAppliesToItsLabels() async throws {
        let page = try await PageHost.loaded(markdown: """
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

    func testImageStylesheetAndFontFromAServer() async throws {
        let server = try await TestServer(files: [
            "/a.png": ("image/png", image()),
            "/a.css": ("text/css", Data("#styled { outline: 5px solid red }".utf8)),
            "/a.ttf": ("font/ttf", XCTUnwrap(Data(base64Encoded: boxesFont))),
        ])
        defer { withExtendedLifetime(server) {} }
        let page = try await PageHost.loaded(markdown: "text")
        try await page.evaluate("""
        document.getElementById('content').innerHTML = `<img src="\(server.address)/a.png">
          <style>@import "\(server.address)/a.css";</style><p id="styled">text</p>
          <style>@font-face { font-family: Boxes; src: url(\(server.address)/a.ttf) } #boxes { font: 16px Boxes }</style><span id="boxes">One</span>`; 0
        """)
        try await page.wait(until: "document.querySelector('#content img').naturalWidth === 7", timeout: 20)
        try await page.wait(until: "getComputedStyle(document.getElementById('styled')).outlineWidth === '5px'", timeout: 20)
        try await page.wait(until: "Math.round(document.getElementById('boxes').getBoundingClientRect().width) === 96", timeout: 20)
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

/// Serves a few files on this computer only.
private final class TestServer {
    private let listener: NWListener
    private let files: [String: (type: String, data: Data)]
    var address: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(files: [String: (type: String, data: Data)]) async throws {
        self.files = files
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.answer(connection, request: Data())
        }
        try await start()
    }

    deinit { listener.cancel() }

    /// Returns when the server has a port, or throws if it does not get one in time.
    private func start() async throws {
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, Error>) in
            var isOver = false
            func finish(_ result: Result<Void, Error>) {
                if !isOver { started.resume(with: result) }
                isOver = true
            }
            listener.stateUpdateHandler = { state in
                if case .ready = state { finish(.success(())) }
                if case .failed(let error) = state { finish(.failure(error)) }
            }
            listener.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { finish(.failure(URLError(.timedOut))) }
        }
    }

    /// Reads until the empty line that ends a request. The first line is like "GET /a.png HTTP/1.1".
    private func answer(_ connection: NWConnection, request: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, let data else { return connection.cancel() }
            let request = request + data
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                return isComplete || error != nil ? connection.cancel() : self.answer(connection, request: request)
            }
            let words = String(decoding: request, as: UTF8.self).split(separator: " ")
            let file = words.count > 1 ? self.files[String(words[1])] : nil
            // Fonts are only used if the server allows that for pages from elsewhere.
            let head = "HTTP/1.1 \(file == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: \(file?.type ?? "text/plain")\r\n"
                + "Content-Length: \(file?.data.count ?? 0)\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + (file?.data ?? Data()), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
