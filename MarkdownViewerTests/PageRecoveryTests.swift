import SwiftUI
import WebKit
import XCTest

/// The document gets a new page when it moves to another folder, and when WebKit's process for the page ends.
@MainActor
final class PageRecoveryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("move \(UUID().uuidString)", isDirectory: true)
    private var old: URL { root.appendingPathComponent("old", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("new", isDirectory: true) }

    private let start = ContinuousClock.now
    private var document = MarkdownDocument(), last = "start"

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
            let webView = try page.webView, coordinator = try page.coordinator, processEnded = coordinator.processEnded
            let isCounted = expectation(description: "The app has decided what to do")
            coordinator.processEnded = {
                processEnded()
                isCounted.fulfill()
            }
            try killProcess(of: page)
            await fulfillment(of: [isCounted], timeout: 30)
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertIdentical(try page.webView, webView)
            XCTAssertEqual(try processID(of: page), 0, "It should not be tried a fourth time")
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
            for end in 1...count { try await reportEnd(of: page, bringsNewPage: end < 4) }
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
        for end in 1...4 { try await reportEnd(of: page, bringsNewPage: end < 4) }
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
        for end in 1...4 { try await reportEnd(of: page, bringsNewPage: end < 4) }
        let empty = try page.webView
        for text in ["other", "text"] { document.text = markdown(text) }
        for _ in 0..<1500 where (try? page.webView) ?? empty === empty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotIdentical(try page.webView, empty)
        try await waitUntilShown("text", from: old, on: page)
    }

    /// SwiftUI tells the view about the edit a moment later. It may also have made another object for the same document.
    func testAnEndRightAfterAnEditCountsForTheNewText() async throws {
        for isOtherObject in [false, true] {
            let page = open("before", in: old)
            try await waitUntilShown("before", from: old, on: page)
            for _ in 1...3 { try await reportEnd(of: page, bringsNewPage: true) }
            if isOtherObject {
                let webView = try page.webView
                document = MarkdownDocument()
                update(page, to: "before", in: old)
                try await Task.sleep(nanoseconds: 200_000_000)
                XCTAssertIdentical(try page.webView, webView)
            }
            document.text = markdown("after")
            for end in 1...4 { try await reportEnd(of: page, bringsNewPage: end < 4) }
        }
    }

    func testAnOldPageDoesNotReplaceTheNewOne() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let oldView = try page.webView, oldCoordinator = try page.coordinator
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        XCTAssertNotIdentical(try page.webView, oldView)
        oldCoordinator.processEnded = { XCTFail("The old page does not matter any more") }
        oldCoordinator.webViewWebContentProcessDidTerminate(oldView)
    }

    /// SwiftUI makes the new page before it lets go of the old one.
    func testOnlyTheNewestPageReportsItsEnd() async throws {
        let newest = WebView.NewestPage()
        var ended: [Int] = [], coordinators: [WebView.Coordinator] = []
        func pages(_ count: Int) -> some View {
            ForEach(0..<count, id: \.self) { number in
                WebView(markdown: "text", baseDirectory: nil, newCoordinator: {
                    coordinators.append(WebView.Coordinator())
                    return coordinators.last!
                }, newest: newest, processEnded: { ended.append(number) })
            }
        }
        let host = PageHost(VStack { pages(1) })
        for (count, expected) in [(1, [0]), (2, [0, 1])] {
            host.update(VStack { pages(count) })
            for _ in 0..<1500 where coordinators.count < count || coordinators.last?.webView?.window == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            for coordinator in coordinators { coordinator.webViewWebContentProcessDidTerminate(try XCTUnwrap(coordinator.webView)) }
            XCTAssertEqual(ended, expected)
        }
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
        let start = ContinuousClock.now
        var ends = ProcessEnds()
        ends.show("text")
        for (second, pages) in [(0, 1), (30, 2), (59, 3), (61, 4), (62, 4), (200, 4)] {
            ends.add(at: start + .seconds(second))
            ends.show("text") // the same, so it does not matter
            XCTAssertEqual(ends.pages, pages, "\(second)")
        }
        ends.show("edited") // Only this ends the wait after too many.
        XCTAssertEqual(ends.pages, 5)
        ends.add(at: start + .seconds(201))
        XCTAssertEqual(ends.pages, 6)
    }

    private func markdown(_ text: String) -> String { "[\(text)](other.md) ![](a.png)" }

    private func open(_ text: String, in folder: URL) -> PageHost {
        document.text = markdown(text)
        return PageHost(content(in: folder, name: "a.md"))
    }

    private func update(_ page: PageHost, to text: String, in folder: URL, name: String = "a.md") {
        document.text = markdown(text)
        page.update(content(in: folder, name: name))
    }

    private func content(in folder: URL, name: String) -> ContentView {
        var content = ContentView(document: document, fileURL: folder.appendingPathComponent(name))
        content.now = { [start] in start }
        return content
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
    private func endProcess(of page: PageHost) async throws {
        let webView = try page.webView
        for _ in 0..<1500 where try processID(of: page) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        try killProcess(of: page)
        for _ in 0..<1500 where (try? page.webView) ?? webView === webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotIdentical(try page.webView, webView, "There should be a new page")
    }

    /// Only says that the process has ended, as WebKit does. The page is not needed for the count.
    private func reportEnd(of page: PageHost, bringsNewPage: Bool, line: UInt = #line) async throws {
        let webView = try page.webView
        try page.coordinator.webViewWebContentProcessDidTerminate(webView)
        for _ in 0..<(bringsNewPage ? 1500 : 25) where (try? page.webView) ?? webView === webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(try page.webView !== webView, bringsNewPage, "There is a new page", line: line)
    }

    private func assertThatAnArrowKeyScrolls(_ page: PageHost, line: UInt = #line) async throws {
        let window = try XCTUnwrap(try page.webView.window)
        for _ in 0..<500 where try window.firstResponder !== page.webView { try await Task.sleep(nanoseconds: 20_000_000) }
        try await page.evaluate("document.body.style.height = '5000px'; 0")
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
