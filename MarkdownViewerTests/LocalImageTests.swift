import WebKit
import XCTest

@MainActor
final class LocalImageTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("images \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = folder.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testLocalImagesAreShown() async throws {
        try write(png(width: 90), to: "store/0123456789")
        let link = try makeFolder("docs").appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("store/0123456789"))
        // ö and ü are spelled in two ways on purpose.
        let files = [
            ("beside.png", "docs/beside.png"), ("images/below.png", "docs/images/below.png"), ("../assets/above.png", "assets/above.png"),
            ("\(folder.path(percentEncoded: true))absolute.png", "absolute.png"), ("<with space.png>", "docs/with space.png"),
            ("100%25.png", "docs/100%.png"), ("a%23b.png", "docs/a#b.png"), ("a%3Fb.png", "docs/a?b.png"),
            ("sch\u{F6}n.png", "docs/sch\u{F6}n.png"), ("gru\u{308}n.png", "docs/gru\u{308}n.png"),
            ("query.png?raw=true#x", "docs/query.png"), ("UPPER.PNG", "docs/UPPER.PNG"),
            ("a%2Fb.png", "docs/a%2Fb.png"), ("a%00.png", "docs/a%00.png"), ("50%.png", "docs/50%.png"), ("a&b=c+d.png", "docs/a&b=c+d.png"),
            ("linked/../parent.png", "docs/parent.png"),
            ("linked/%2E%2e/escaped.png", "docs/escaped.png"), ("missing/.%2E/dots.png", "docs/dots.png"), ("ending%2epng", "docs/ending.png"),
            ("//\(folder.path(percentEncoded: true))docs/missing/%2E%2E/slashes.png", "docs/slashes.png"), ("a%2Eb:colon.png", "docs/a.b:colon.png"),
            ("//localhost\(folder.path(percentEncoded: true))docs/here.png", "docs/here.png"), ("../docs/./again.png", "docs/again.png"),
            ("photos/.file/id=logo.png", "docs/photos/.file/id=logo.png"), ("photos%2F.file/id=logo.png", "docs/photos%2F.file/id=logo.png"),
        ]
        for (index, file) in files.enumerated() { try write(png(width: index + 1), to: file.1) }
        try write(png(width: 93), to: "docs/a/b.png") // not the one meant by a%2Fb.png
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("docs/linked"), withDestinationURL: folder.appendingPathComponent("store"))
        try write(png(width: 94), to: "parent.png") // not the one meant by linked/../parent.png
        try write(Data("<svg xmlns='http://www.w3.org/2000/svg' width='91' height='5'/>".utf8), to: "docs/drawing.svg")
        let figure = NSView(frame: NSRect(x: 0, y: 0, width: 92, height: 5))
        try write(figure.dataWithPDF(inside: figure.bounds), to: "docs/figure.pdf")

        let page = PageHost(markdown: (files.map(\.0) + ["link.png", "drawing.svg", "figure.pdf"]).map { "![](\($0))" }.joined(separator: "\n"),
                            baseDirectory: folder.appendingPathComponent("docs", isDirectory: true))
        try await waitForWidths(Array(1...files.count) + [90, 91, 92], on: page)
    }

    /// The slashes after "?" are no folders, and nothing is deeper than macOS allows.
    func testAnAddressWithVeryManySlashesIsNoProblem() async throws {
        try write(png(width: 7), to: "a.png")
        let slashes = String(repeating: "/", count: 200_000), folders = String(repeating: "x/", count: 100_000)
        for (address, isShown) in [("a.png?" + slashes, true), ("a.png#" + slashes, true), ("https://127.0.0.1/" + folders, false),
                                   (folders + String(repeating: "../", count: 100_000) + "a.png", true)] {
            let page = PageHost(markdown: "start", baseDirectory: folder)
            try await page.wait(until: "document.querySelector('#content p')", timeout: 60)
            try await page.settle()
            let length = try await page.webView.callAsyncJavaScript("""
                let longest = 0;
                const { URL } = window;
                window.URL = function (address, base) { longest = Math.max(longest, base.length); return new URL(address, base); };
                render(`![](${address})`);
                window.URL = URL;
                return longest;
                """, arguments: ["address": address], contentWorld: .page) as? Int
            XCTAssertLessThan(length ?? .max, 100_000, String(address.prefix(20)))
            XCTAssertEqual((length ?? 0) > 0, isShown, "Only addresses that can be local are worked out, because others can hold a whole picture")
            if isShown { try await waitForWidths([7], on: page) }
            let source = try await page.evaluate("document.querySelector('#content img').getAttribute('src')") as? String
            XCTAssertEqual(source == address, !isShown)
            XCTAssertLessThan(source?.count ?? .max, address.count + 100, "WebKit refuses very long addresses")
        }
    }

    func testAnAddressCanClimbAnyNumberOfFolders() async throws {
        try write(png(width: 7), to: "a.png")
        let deep = try makeFolder(String(repeating: "d/", count: 120))
        try await waitForWidths([7], on: PageHost(markdown: "![](\(String(repeating: "../", count: 120))a.png)", baseDirectory: deep))
    }

    /// The file is red, but the part of it that the address asks for is blue.
    func testAnAddressCanChooseAPartOfAnSVG() async throws {
        try write(Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"><style>rect { fill: #f00 } rect:target { fill: #00f }</style>
        <rect id="part" width="100" height="100"/></svg>
        """.utf8), to: "a.svg")
        for (address, isBlue) in [("a.svg", false), ("a.svg#part", true)] {
            let page = PageHost(markdown: "![](\(address))", baseDirectory: folder)
            try await waitForWidths([100], on: page)
            let place = try await page.evaluate("(({ x, y }) => [x, y])(document.querySelector('#content img').getBoundingClientRect())") as? [Double] ?? []
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(x: place[0] + 40, y: place[1] + 40, width: 10, height: 10)
            let picture = try await page.webView.takeSnapshot(configuration: configuration)
            let data = try XCTUnwrap(picture.tiffRepresentation)
            let color = try XCTUnwrap(NSBitmapImageRep(data: data)?.colorAt(x: 5, y: 5)?.usingColorSpace(.sRGB))
            XCTAssertEqual(color.blueComponent > 0.5, isBlue, address)
            XCTAssertEqual(color.redComponent > 0.5, !isBlue, address)
        }
    }

    func testDocumentWithoutAFileShowsImagesByAbsolutePath() async throws {
        try write(png(width: 7), to: "a.png")
        try await waitForWidths([7], on: PageHost(markdown: "![](\(folder.path(percentEncoded: true))a.png)"))
    }

    func testTheAddressOfTheFolderCanBeWrittenInOtherWays() async throws {
        try write(png(width: 7), to: "a.png")
        let path = folder.path(percentEncoded: true)
        for start in ["file://localhost", "file://%6cocalHost", "FILE://", "file:"] {
            try await waitForWidths([7], on: PageHost(markdown: "![](a.png)", baseDirectory: try XCTUnwrap(URL(string: start + path))))
        }
    }

    /// The bridge works addresses out in folders with a made-up name.
    func testAnAddressCanHaveTheMadeUpName() async throws {
        for (index, name) in ["made-up0.5", "made-up0.25"].enumerated() { try write(png(width: index + 1), to: name + "/a.png") }
        try write(png(width: 3), to: "a.png")
        let page = PageHost(markdown: "start", baseDirectory: folder)
        try await page.wait(until: "document.querySelector('#content p')", timeout: 60)
        try await page.settle()
        let markdown = ["made-up0.5/a.png", "made-up0.25/a.png", "a.png?made-up0.5/made-up0.25/"].map { "![](\($0))" }.joined(separator: " ")
        try await page.webView.callAsyncJavaScript("let calls = 0; Math.random = () => [0.5, 0.25, 0.125][calls++ % 3]; render(markdown)", arguments: ["markdown": markdown], contentWorld: .page)
        try await waitForWidths([1, 2, 3], on: page)
    }

    /// WebKit writes the name of a server in small letters, so it can become the made-up one.
    func testAServerCanHaveTheMadeUpName() async throws {
        let page = PageHost(markdown: "start", baseDirectory: folder)
        try await page.wait(until: "document.querySelector('#content p')", timeout: 60)
        try await page.settle()
        let source = try await page.webView.callAsyncJavaScript("""
            Math.random = () => 2 ** -24;
            render('![](//MADE-UP5.960464477539063E-8/a.png)');
            return document.querySelector('#content img').getAttribute('src');
            """, contentWorld: .page) as? String
        XCTAssertEqual(source, "local-image:///?file%3A%2F%2Fmade-up5.960464477539063e-8%2Fa.png")
    }

    /// Such an address would start at the folder that the app was started in.
    func testAnAddressWithoutAWholePathIsNotRead() throws {
        let images = LocalImages(folder: folder)
        var opened: [String] = []
        images.openFile = { opened.append($0); return -1 }
        try write(png(width: 7), to: "a.png")
        let here = FileManager.default.currentDirectoryPath
        defer { FileManager.default.changeCurrentDirectoryPath(here) }
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(folder.path))
        XCTAssertNil(images.open(try address(of: "file:a.png")))
        XCTAssertEqual(opened, [])
    }

    /// This Mac can have a file at the same path.
    func testNothingIsReadHereForAFolderOnAServer() throws {
        try write(png(width: 7), to: "a.png")
        for host in ["server", "user@localhost", "localhost:80"] {
            let images = LocalImages(folder: try XCTUnwrap(URL(string: "file://" + host + folder.path(percentEncoded: true))))
            XCTAssertNil(images.open(try address(of: "a.png")), host)
        }
        XCTAssertNotNil(LocalImages(folder: folder).open(try address(of: "a.png")))
    }

    func testAddressOfAWebImageStaysAsItIs() async throws {
        let page = PageHost(markdown: "![text](http://127.0.0.1/a.png?file: \"title\")", baseDirectory: folder)
        try await page.wait(until: """
            document.querySelector('#content p')?.innerHTML === '<img src="http://127.0.0.1/a.png?file:" alt="text" title="title">'
            """, timeout: 60)
    }

    func testAnInvalidAddressDoesNotStopTheRest() async throws {
        try write(png(width: 7), to: "a.png")
        let page = PageHost(markdown: "![](//[/b.png)\n\n![](a.png)", baseDirectory: folder)
        try await waitForWidths([7], on: page)
        let address = try await page.evaluate("document.querySelector('#content img').getAttribute('src')") as? String
        XCTAssertEqual(address, "//%5B/b.png")
    }

    /// A style in a diagram could find it there and tell a web server.
    func testThePageDoesNotSayWhereTheDocumentIs() async throws {
        let page = PageHost(markdown: "![](a.png) ![](../b.png) ![]() ![](#c) ![](\u{F6}.png?v=1) ![](o\u{308}.png) ![](d.png?) ![](d.png#) ![](d.svg?#e?f) ![](e.png?') ![](e.png?%27)", baseDirectory: folder)
        try await page.wait(until: "document.querySelectorAll('#content img').length === 11", timeout: 60)
        let addresses = try await page.evaluate("Array.from(document.querySelectorAll('#content img'), image => image.getAttribute('src'))") as? [String]
        XCTAssertEqual(addresses, ["a.png", "..%2Fb.png", "", "#c", "%25C3%25B6.png?v=1", "o%25CC%2588.png", "d.png?", "d.png#", "d.svg?#e?f", "e.png?'", "e.png?%27"].map { "local-image:///?.%2F" + $0 })
        let html = try await page.evaluate("document.documentElement.outerHTML") as? String
        let id = try XCTUnwrap(folder.lastPathComponent.split(separator: " ").last)
        XCTAssertEqual(html?.contains(id), false, html ?? "nil")
    }

    func testOnlyRegularFilesWithTheNameOfAnImageOrPDFAreOpened() throws {
        try write(png(width: 7), to: "a.png")
        try write(png(width: 7), to: "a.txt")
        try write(png(width: 7), to: "secret")
        try makeFolder("folder.png")
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/device.png", withDestinationPath: "/dev/zero")
        XCTAssertEqual(mkfifo(folder.path + "/pipe.png", 0o600), 0)
        let images = LocalImages(folder: folder), openFile = images.openFile
        var opened: [String] = []
        images.openFile = { opened.append($0); return openFile($0) }
        for name in ["a.txt", "secret", "secret%00.png", "folder.png", "device.png", "pipe.png", "missing.png"] {
            XCTAssertNil(images.open(try address(of: name)), name)
        }
        for host in ["server", ":80", "user@", "%FF"] {
            XCTAssertNil(images.open(try address(of: "//\(host)\(folder.path(percentEncoded: true))a.png")), host)
        }
        for other in ["http://127.0.0.1/a.png", "data:image/png,a.png", ""] { XCTAssertNil(images.open(try address(of: other)), other) }
        XCTAssertNil(images.open(try XCTUnwrap(URL(string: "local-image:///a.png"))))
        XCTAssertEqual(opened, [])
        XCTAssertEqual(images.open(try address(of: "a.png"))?.type, .png)
        XCTAssertEqual(opened, [folder.path + "/a.png"])
        // Some volumes tell the two spellings of ö apart. Swift does not, so compare the bytes.
        for name in ["\u{F6}.png", "o\u{308}.png"] {
            try write(png(width: 7), to: name)
            XCTAssertNotNil(images.open(try address(of: XCTUnwrap(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)))))
            XCTAssertEqual(opened.last.map { Array($0.utf8) }, Array((folder.path + "/" + name).utf8))
        }
    }

    func testAFileThatIsReplacedByAPipeJustBeforeItIsOpenedIsClosedAgain() throws {
        try write(png(width: 7), to: "a.png")
        let pipe = folder.path + "/pipe", images = LocalImages(folder: folder)
        XCTAssertEqual(mkfifo(pipe, 0o600), 0)
        var descriptor: Int32 = -1
        images.openFile = { _ in
            descriptor = Darwin.open(pipe, O_RDONLY | O_NONBLOCK)
            return descriptor
        }
        XCTAssertNil(images.open(try address(of: "a.png")))
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let writer = Darwin.open(pipe, O_WRONLY | O_NONBLOCK), error = errno
        XCTAssertEqual(writer, -1, "Something still has the pipe open for reading")
        XCTAssertEqual(error, ENXIO)
    }

    /// It stands for one file, but that file can move and leave its path to another one before it is opened.
    func testAFileReferenceIsNotRead() throws {
        try write(png(width: 7), to: "a.png")
        let file = CFURLCreateFileReferenceURL(nil, folder.appendingPathComponent("a.png") as CFURL, nil)?.takeRetainedValue()
        let reference = CFURLGetString(try XCTUnwrap(file)) as String
        let path = try XCTUnwrap(URLComponents(string: reference)?.percentEncodedPath)
        let up = String(repeating: "../", count: folder.pathComponents.count - 1)
        for text in [reference, "FILE://localhost" + path, path, up + path.dropFirst(), reference + "#\u{F6}", reference.replacingOccurrences(of: ".file", with: "%2Efile")] {
            let images = LocalImages(folder: folder)
            var opened: [String] = []
            images.openFile = { opened.append($0); return -1 }
            XCTAssertNil(images.open(try address(of: text)))
            XCTAssertEqual(opened, [], text)
        }
    }

    func testOpeningAPipeDoesNotWait() {
        let pipe = folder.path + "/pipe.png", openFile = LocalImages(folder: folder).openFile
        XCTAssertEqual(mkfifo(pipe, 0o600), 0)
        let opened = expectation(description: "opened")
        DispatchQueue.global().async {
            XCTAssertEqual(close(openFile(pipe)), 0)
            opened.fulfill()
        }
        wait(for: [opened], timeout: 60)
    }

    func testALargeImageArrivesInParts() async throws {
        let data = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try write(data, to: "large.png")
        let answers = try await request("large.png")
        XCTAssertEqual(answers.events, ["image/png", "1000000 bytes", "1000000 bytes", "500000 bytes", "end"])
        XCTAssertEqual(answers.data, data)
        XCTAssertEqual(answers.opened, ["away from the main thread"])
        XCTAssertEqual(answers.read, Array(repeating: "away from the main thread", count: 3))
    }

    func testAFileThatKeepsGrowingIsReadUpToTheSizeItHad() async throws {
        try write(Data(count: 1_500_000), to: "growing.png")
        let writer = try FileHandle(forWritingTo: folder.appendingPathComponent("growing.png"))
        try writer.seekToEnd()
        var parts = 0
        let answers = try await request("growing.png", beforeReading: {
            parts += 1
            if parts < 10 { try writer.write(contentsOf: Data(count: 1_000_000)) }
        })
        XCTAssertEqual(answers.events, ["image/png", "1000000 bytes", "500000 bytes", "end"])
    }

    func testAFileThatShrinksEndsEarly() async throws {
        try write(Data(count: 2_500_000), to: "shrinking.png")
        let path = folder.path + "/shrinking.png"
        let answers = try await request("shrinking.png", beforeReading: { XCTAssertEqual(truncate(path, 1_200_000), 0) })
        XCTAssertEqual(answers.events, ["image/png", "1000000 bytes", "200000 bytes", "end"])
    }

    func testAMissingImageIsReported() async throws {
        let answers = try await request("missing.png")
        XCTAssertEqual(answers.events, ["error"])
    }

    /// WebKit raises an exception for any answer after that.
    func testAStoppedRequestGetsNoMoreAnswers() async throws {
        try write(Data(count: 2_500_000), to: "large.png")
        let all = ["image/png", "1000000 bytes", "1000000 bytes", "500000 bytes"]
        for count in 0...all.count {
            let answers = try await request("large.png", stopAfter: count)
            XCTAssertEqual(answers.events, Array(all.prefix(count)))
            XCTAssertEqual(answers.opened, count == 0 ? [] : ["away from the main thread"])
            XCTAssertEqual(answers.read.count, min(count, 3), "At most one more part")
        }
        for opens in [true, false] {
            let answers = try await request("large.png", stopWhileOpening: opens)
            XCTAssertEqual(answers.events, [], "opens: \(opens)")
        }
    }

    func testAFileThatDoesNotAnswerDoesNotHoldUpOthers() async throws {
        try write(png(width: 7), to: "a.png")
        try write(png(width: 7), to: "slow.png")
        let images = LocalImages(folder: folder), openFile = images.openFile, webView = WKWebView(), slow = Answers(), other = Answers()
        let answering = DispatchSemaphore(value: 0), isWaiting = expectation(description: "The slow file is being opened")
        defer { answering.signal() }
        images.openFile = {
            if $0.hasSuffix("slow.png") {
                isWaiting.fulfill()
                _ = answering.wait(timeout: .now() + 60)
            }
            return openFile($0)
        }
        images.webView(webView, start: RecordingTask(try address(of: "slow.png"), slow))
        await fulfillment(of: [isWaiting], timeout: 20)
        images.webView(webView, start: RecordingTask(try address(of: "a.png"), other))
        for _ in 0..<1000 where other.events.last != "end" { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(other.events.last, "end")
        XCTAssertEqual(slow.events, [])
        answering.signal()
        for _ in 0..<1000 where !images.running.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(slow.events.last, "end")
    }

    /// Asks for an image as WebKit does, and returns the answers when the app has let go of the request.
    private func request(_ name: String, stopAfter count: Int? = nil, stopWhileOpening opens: Bool? = nil,
                         beforeReading: @escaping () throws -> Void = {}) async throws -> Answers {
        let images = LocalImages(folder: folder), webView = WKWebView(), answers = Answers()
        let openFile = images.openFile, readPart = images.readPart
        func thread() -> String { Thread.isMainThread ? "on the main thread" : "away from the main thread" }
        weak var pending: RecordingTask?
        images.openFile = {
            answers.opened.append(thread())
            guard let opens else { return openFile($0) }
            DispatchQueue.main.sync { if let pending { images.webView(webView, stop: pending) } }
            return opens ? openFile($0) : -1
        }
        images.readPart = {
            answers.read.append(thread())
            try beforeReading()
            return try readPart($0, $1)
        }
        do {
            let task = RecordingTask(try address(of: name), answers)
            pending = task
            answers.onEvent = { [unowned answers] in
                if answers.events.count == count, let pending { images.webView(webView, stop: pending) }
            }
            images.webView(webView, start: task)
            if count == 0 { images.webView(webView, stop: task) }
        }
        for _ in 0..<3000 where pending != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        answers.onEvent = {}
        (images.openFile, images.readPart) = (openFile, readPart) // They hold on to the handler.
        XCTAssertNil(pending, "The request is still being answered")
        XCTAssertTrue(images.running.isEmpty)
        return answers
    }

    private func waitForWidths(_ widths: [Int], on page: PageHost, line: UInt = #line) async throws {
        // WebKit itself may read files in some folders, which would prove nothing.
        let shown = "Array.from(document.querySelectorAll('#content img[src^=\"local-image:\"]'), image => image.complete && image.naturalWidth).join()"
        try await page.wait(until: "\(shown) === '\(widths.map(String.init).joined(separator: ","))'", timeout: 60, line: line)
    }

    private func address(of image: String) throws -> URL {
        try XCTUnwrap(URL(string: "local-image:///?" + XCTUnwrap(image.addingPercentEncoding(withAllowedCharacters: .alphanumerics))))
    }

    @discardableResult
    private func makeFolder(_ path: String) throws -> URL {
        let new = folder.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        return new
    }

    private func write(_ data: Data, to path: String) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    private func png(width: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 5, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
}

private final class Answers {
    var events: [String] = [] { didSet { XCTAssertTrue(Thread.isMainThread, "WebKit stops requests there"); onEvent() } }
    var data = Data()
    var opened: [String] = []
    var read: [String] = []
    var onEvent = {}
}

/// Stands in for a request by WebKit, and writes down the answers.
private final class RecordingTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    private let answers: Answers

    init(_ url: URL, _ answers: Answers) {
        request = URLRequest(url: url)
        self.answers = answers
    }

    func didReceive(_ response: URLResponse) { answers.events.append(response.mimeType ?? "no type") }
    func didReceive(_ data: Data) { answers.data += data; answers.events.append("\(data.count) bytes") }
    func didFinish() { answers.events.append("end") }
    func didFailWithError(_ error: any Error) { answers.events.append("error") }
}
