import SwiftUI
import WebKit
import XCTest

private final class CountingRecovery: PageRecovery {
    private(set) var ends = 0

    override func processEnded() {
        super.processEnded()
        ends += 1
    }
}

/// Keeps a click, as if WebKit asked about it later.
private final class ClickHolder: NSObject, WKNavigationDelegate {
    private(set) var held: (action: WKNavigationAction, decide: (WKNavigationActionPolicy) -> Void)?

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        held = (navigationAction, decisionHandler)
    }
}

/// The document gets a new page when it moves to another folder, and when WebKit's process for the page ends.
@MainActor
final class PageRecoveryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("move \(UUID().uuidString)", isDirectory: true)
    private var old: URL { root.appendingPathComponent("old", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("new", isDirectory: true) }

    private let start = ContinuousClock.now
    private var document = MarkdownDocument(), recovery = CountingRecovery(), last = "start"

    override func setUpWithError() throws {
        for (folder, width) in [(old, 10), (new, 20)] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            try XCTUnwrap(image?.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("a.png"))
        }
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// The pictures have the same name but not the same width.
    func testLinksAndImagesFollowADocumentThatMoves() async throws {
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        for (text, folder) in [("before", new), ("after", old), ("later", old), ("again", new)] {
            update(page, to: text, in: folder)
            try await waitUntilShown(text, from: folder, on: page)
            let workspace = RecordingWorkspace(), file = folder.appendingPathComponent("other.md")
            try Data().write(to: file)
            try page.coordinator.workspace = workspace
            try await page.evaluate("document.querySelector('#content a').click()")
            for _ in 0..<1500 where workspace.requests.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(workspace.requests, ["open \(file.resolvingSymlinksInPath().absoluteString) in \(Bundle.main.bundlePath)"])
        }
    }

    /// Nobody has clicked on the page.
    func testTheArrowKeysScrollEachNewPage() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        try await assertThatAnArrowKeyScrolls(page)
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        try await assertThatAnArrowKeyScrolls(page)
        try await endProcess(of: page)
        try await waitUntilShown("text", from: new, on: page)
        try await assertThatAnArrowKeyScrolls(page)
    }

    /// The edit of the file with the new name only arrives if the new name has.
    func testAnEditOrANewNameKeepsThePage() async throws {
        for name in ["a.md", "b.md"] { try Data(markdown("before").utf8).write(to: old.appendingPathComponent(name)) }
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        let webView = try page.webView
        update(page, to: "before", in: old, name: "b.md")
        try await Task.sleep(nanoseconds: 500_000_000)
        try Data(markdown("after").utf8).write(to: old.appendingPathComponent("b.md"))
        try await waitUntilShown("after", from: old, on: page)
        XCTAssertIdentical(try page.webView, webView)
    }

    /// The two spellings of é are different on purpose. All this happens within a minute, whatever the real time is.
    func testAfterTheFourthEndOnlyAnEditBringsTheDocumentBack() async throws {
        let page = open("start", in: old)
        try await waitUntilShown("start", from: old, on: page)
        for (before, text) in [("caf\u{E9}", "cafe\u{301}"), ("cafe\u{301}", "caf\u{E9}")] {
            // An edit starts the count again, so these are never too many.
            for edit in ["one", before] {
                for _ in 1...3 {
                    try await endProcess(of: page)
                    try await waitUntilShown(last, from: old, on: page)
                }
                let webView = try page.webView
                update(page, to: edit, in: old)
                last = edit
                try await waitUntilShown(edit, from: old, on: page)
                XCTAssertIdentical(try page.webView, webView)
            }
            for _ in 1...3 {
                try await endProcess(of: page)
                try await waitUntilShown(last, from: old, on: page)
            }
            let webView = try page.webView
            try await endProcess(of: page, bringsNewPage: false)
            XCTAssertIdentical(try page.webView, webView)
            update(page, to: text, in: old)
            last = text
            try await waitUntilShown(text, from: old, on: page)
        }
    }

    /// After three ends the next one would be too many, and after four the window is empty.
    func testAMoveStartsTheCountAgain() async throws {
        for (count, folders) in [(3, [new]), (3, [new, old]), (4, [new])] {
            let page = open("text", in: old)
            try await waitUntilShown("text", from: old, on: page)
            for end in 1...count { try await endProcess(of: page, bringsNewPage: end < 4) }
            for folder in folders {
                update(page, to: "text", in: folder)
                try await waitUntilShown("text", from: folder, on: page)
            }
            for end in 1...4 { try await reportEnd(of: page, bringsNewPage: end < 4) }
        }
    }

    func testAfterTooManyEndsOneEditMakesANewPageAndTheNextKeepsIt() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        for end in 1...4 { try await endProcess(of: page, bringsNewPage: end < 4) }
        let empty = try page.webView
        update(page, to: "after", in: old)
        try await waitUntilShown("after", from: old, on: page)
        let webView = try page.webView
        XCTAssertNotIdentical(webView, empty)
        update(page, to: "later", in: old)
        try await waitUntilShown("later", from: old, on: page)
        XCTAssertIdentical(try page.webView, webView)
    }

    /// SwiftUI only compares what there is when it updates the view.
    func testAnEditThatIsUndoneAtOnceBringsTheDocumentBackToo() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        for end in 1...4 { try await endProcess(of: page, bringsNewPage: end < 4) }
        let empty = try page.webView
        for text in ["other", "text"] { document.text = markdown(text) }
        for _ in 0..<1500 where (try? page.webView) ?? empty === empty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotIdentical(try page.webView, empty)
        try await waitUntilShown("text", from: old, on: page)
    }

    /// SwiftUI tells the view about the edit a moment later. It may also have made another object for the document before.
    func testAnEndRightAfterAnEditCountsForTheNewText() async throws {
        for isOtherObject in [false, true] {
            let page = open("before", in: old)
            try await waitUntilShown("before", from: old, on: page)
            if isOtherObject {
                let webView = try page.webView
                document = MarkdownDocument()
                update(page, to: "other", in: old)
                for _ in 0..<1500 where recovery.text != document.text { try await Task.sleep(nanoseconds: 20_000_000) }
                XCTAssertEqual(recovery.text, document.text)
                XCTAssertIdentical(try page.webView, webView)
            }
            for _ in 1...3 { try await reportEnd(of: page, bringsNewPage: true) }
            document.text = markdown("after")
            for end in 1...4 {
                try await reportEnd(of: page, bringsNewPage: end < 4)
                try await waitUntilShown("after", from: old, on: page)
            }
        }
    }

    /// The page stays, but nothing in it may hold on to the old text.
    func testThePageLetsGoOfADocumentThatWasReplaced() async throws {
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        weak var previous: MarkdownDocument?
        previous = document
        document = MarkdownDocument()
        update(page, to: "after", in: old)
        try await waitUntilShown("after", from: old, on: page)
        for _ in 0..<500 where previous != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(previous)
    }

    func testAPageThatIsGoneDoesNotAskForANewOne() async throws {
        let host = PageHost(WebView(markdown: "text", baseDirectory: nil, recovery: recovery))
        try await host.wait(until: "document.querySelector('#content p')", timeout: 60)
        let webView = try host.webView, coordinator = try host.coordinator
        coordinator.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 1)
        host.update(EmptyView())
        for _ in 0..<1500 where webView.window != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        coordinator.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 1)
    }

    /// SwiftUI makes the new page before it lets go of the old one. Here each has its own window, so that both stay.
    func testAPageDoesNothingMoreOnceThereIsANewOne() async throws {
        func open() async throws -> PageHost {
            let host = PageHost(WebView(markdown: "[text](https://example.invalid/)", baseDirectory: old, recovery: recovery))
            try await host.wait(until: "document.querySelector('#content a')", timeout: 60)
            try await host.settle()
            return host
        }
        let page = try await open(), webView = try page.webView, coordinator = try page.coordinator, window = try XCTUnwrap(webView.window)
        let workspace = RecordingWorkspace(), clicks = ClickHolder(), images = try XCTUnwrap(coordinator.images)
        coordinator.workspace = workspace
        webView.navigationDelegate = clicks
        try await page.evaluate("document.querySelector('#content a').click()")
        let isOpening = expectation(description: "An image is being opened"), answer = DispatchSemaphore(value: 0), openFile = images.openFile
        images.openFile = {
            isOpening.fulfill()
            _ = answer.wait(timeout: .now() + 60)
            return openFile($0)
        }
        try await page.evaluate("window.late = new Image(); late.src = 'local-image:///?a.png'; 0")
        await fulfillment(of: [isOpening], timeout: 60)
        for _ in 0..<1500 where clicks.held == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        webView.navigationDelegate = coordinator
        XCTAssertEqual(images.running.count, 1)

        let newPage = try await open()
        XCTAssertTrue(images.running.isEmpty, "Nobody needs the image any more")
        try await page.evaluate("later = new Image(); later.src = 'local-image:///?a.png#later'; 0") // must not be opened
        answer.signal()
        let click = try XCTUnwrap(clicks.held)
        coordinator.webView(webView, decidePolicyFor: click.action) {
            XCTAssertEqual($0, .cancel)
            click.decide($0)
        }
        XCTAssertEqual(workspace.requests, [])
        coordinator.pendingMarkdown = "late"
        coordinator.webView(webView, didFinish: coordinator.templateNavigation)
        let text = try await page.evaluate("document.querySelector('#content').textContent.trim()") as? String
        XCTAssertEqual(text, "text")
        XCTAssertTrue(window.makeFirstResponder(nil))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertIdentical(window.firstResponder, window)
        XCTAssertTrue(images.running.isEmpty)
        coordinator.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 0)
        try newPage.coordinator.webViewWebContentProcessDidTerminate(newPage.webView)
        XCTAssertEqual(recovery.pages, 1)
    }

    func testThePageTakesTheKeyboardOnlyWhenNothingElseHasIt() async throws {
        let field = NSTextField()
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let oldView = try page.webView, window = try XCTUnwrap(oldView.window), content = try XCTUnwrap(window.contentView)
        content.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotNil(field.currentEditor(), "The field should still have the keyboard")
        XCTAssertIdentical(window.firstResponder, field.currentEditor())

        // The old page goes only after the new one has looked who has the keyboard.
        content.addSubview(oldView)
        XCTAssertTrue(window.makeFirstResponder(oldView))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertIdentical(window.firstResponder, oldView)
        oldView.removeFromSuperview()
        for _ in 0..<500 where try window.firstResponder !== page.webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertIdentical(window.firstResponder, try page.webView)
    }

    func testOnlyTheLastMinuteCounts() {
        var time = start
        let recovery = PageRecovery(now: { time })
        recovery.show("text")
        for (second, pages) in [(0, 1), (30, 2), (59, 3), (61, 4), (62, 4), (200, 4)] {
            time = start + .seconds(second)
            recovery.processEnded()
            recovery.show("text") // the same, so it does not matter
            XCTAssertEqual(recovery.pages, pages, "\(second)")
        }
        recovery.show("edited") // Only this ends the wait after too many.
        XCTAssertEqual(recovery.pages, 5)
        recovery.processEnded()
        XCTAssertEqual(recovery.pages, 6)
    }

    /// The old page can still report its end when the new one is there already.
    func testOnlyAPageInAnotherFolderStartsTheCountAgain() {
        let recovery = PageRecovery(now: { [start] in start })
        let webView = WKWebView(), pages = (0..<6).map { _ in WebView.Coordinator() }
        func end(_ page: WebView.Coordinator) -> Bool {
            let before = recovery.pages
            page.webViewWebContentProcessDidTerminate(webView)
            return recovery.pages > before
        }
        for (index, page) in pages.enumerated() {
            page.recovery = recovery
            recovery.use(page, in: index < 2 ? old : new)
            if index > 0 { XCTAssertFalse(end(pages[index - 1])) }
            XCTAssertEqual(end(page), index < 5, "\(index)")
        }
    }

    private func markdown(_ text: String) -> String { "[\(text)](other.md) ![](a.png)" }

    private func open(_ text: String, in folder: URL) -> PageHost {
        document.text = markdown(text)
        recovery = CountingRecovery(now: { [start] in start })
        return PageHost(content(in: folder, name: "a.md"))
    }

    private func update(_ page: PageHost, to text: String, in folder: URL, name: String = "a.md") {
        document.text = markdown(text)
        page.update(content(in: folder, name: name))
    }

    private func content(in folder: URL, name: String) -> ContentView {
        ContentView(document: document, fileURL: folder.appendingPathComponent(name), recovery: self.recovery)
    }

    private func processID(of page: PageHost) throws -> Int32 {
        try XCTUnwrap(try page.webView.value(forKey: "_webProcessIdentifier") as? Int32)
    }

    /// Kills the process of this test's own page.
    private func killProcess(of page: PageHost) throws {
        let id = try processID(of: page)
        guard id > 0, kill(id, SIGKILL) == 0 else { throw POSIXError(.ESRCH) }
    }

    /// Kills it as soon as there is one, and waits for the new page.
    private func endProcess(of page: PageHost, bringsNewPage: Bool = true, line: UInt = #line) async throws {
        for _ in 0..<1500 where try processID(of: page) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        let ends = recovery.ends
        try await expectNewPage(bringsNewPage, on: page, line: line) {
            try killProcess(of: page)
            for _ in 0..<1500 where recovery.ends == ends { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(recovery.ends, ends + 1, line: line)
        }
        guard !bringsNewPage else { return }
        let webView = try page.webView, pages = recovery.pages
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(recovery.pages, pages, "It should not be tried later either", line: line)
        XCTAssertIdentical(try page.webView, webView, line: line)
        XCTAssertEqual(try processID(of: page), 0, line: line)
    }

    /// Only says that the process has ended, as WebKit does.
    private func reportEnd(of page: PageHost, bringsNewPage: Bool, line: UInt = #line) async throws {
        try await expectNewPage(bringsNewPage, on: page, line: line) {
            try page.coordinator.webViewWebContentProcessDidTerminate(page.webView)
        }
    }

    /// The decision is made at once, and SwiftUI makes the new page later.
    private func expectNewPage(_ isExpected: Bool, on page: PageHost, line: UInt, after end: () async throws -> Void) async throws {
        let webView = try page.webView, pages = recovery.pages
        try await end()
        XCTAssertEqual(recovery.pages, isExpected ? pages + 1 : pages, line: line)
        guard isExpected else { return }
        for _ in 0..<1500 where (try? page.webView) ?? webView === webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotIdentical(try page.webView, webView, line: line)
    }

    private func assertThatAnArrowKeyScrolls(_ page: PageHost, line: UInt = #line) async throws {
        let window = try XCTUnwrap(try page.webView.window)
        for _ in 0..<500 where try window.firstResponder !== page.webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertIdentical(window.firstResponder, try page.webView, line: line)
        try await page.evaluate("document.body.style.height = '5000px'; scrollTo(0, 0); 0")
        try await page.wait(until: "scrollY === 0", timeout: 30, line: line)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        for _ in 0..<50 { // The page may not be ready for the first ones.
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                windowNumber: window.windowNumber, context: nil, characters: down,
                                                                charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125)))
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            if try await page.evaluate("scrollY > 0") as? Bool == true { return }
        }
        XCTFail("The arrow key should scroll the page", line: line)
    }

    private func waitUntilShown(_ text: String, from folder: URL, on page: PageHost, line: UInt = #line) async throws {
        let expected = [text, folder.appendingPathComponent("other.md").absoluteString]
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(expected), encoding: .utf8))
        try await page.wait(until: """
            (link => JSON.stringify([link?.textContent, link?.href]) === JSON.stringify(\(json)))(document.querySelector('#content a'))
              && document.querySelector('#content img').naturalWidth === \(folder == old ? 10 : 20)
            """, timeout: 30, line: line)
    }
}
