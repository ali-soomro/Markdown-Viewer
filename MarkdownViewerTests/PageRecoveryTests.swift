import SwiftUI
import WebKit
import XCTest

/// The document gets a new page when it moves to another folder, and when WebKit's process for the page ends.
@MainActor
final class PageRecoveryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("move \(UUID().uuidString)", isDirectory: true)
    private var old: URL { root.appendingPathComponent("old", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("new", isDirectory: true) }

    private let document = MarkdownDocument(), start = ContinuousClock.now
    private var last = "start"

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
                for _ in 1...3 { try await endProcess(of: page) }
                try await waitUntilShown(last, from: old, on: page)
                let webView = try page.webView
                update(page, to: edit, in: old)
                last = edit
                try await waitUntilShown(edit, from: old, on: page)
                XCTAssertIdentical(try page.webView, webView)
            }
            for _ in 1...3 { try await endProcess(of: page) }
            try await waitUntilShown(last, from: old, on: page)
            let webView = try page.webView
            try killProcess(of: page)
            for _ in 0..<1500 where try processID(of: page) != 0 { try await Task.sleep(nanoseconds: 20_000_000) }
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertIdentical(try page.webView, webView)
            XCTAssertEqual(try processID(of: page), 0, "It should not be tried a fourth time")
            update(page, to: text, in: old)
            last = text
            try await waitUntilShown(text, from: old, on: page)
        }
    }

    func testAMoveBringsTheDocumentBackTooAndThenEditsKeepThePage() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        for _ in 1...4 {
            let webView = try page.webView
            try page.coordinator.webViewWebContentProcessDidTerminate(webView)
            for _ in 0..<50 where (try? page.webView) ?? webView === webView { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        let webView = try page.webView
        update(page, to: "after", in: new)
        try await waitUntilShown("after", from: new, on: page)
        XCTAssertIdentical(try page.webView, webView)
    }

    func testAnOldPageDoesNotReplaceTheNewOne() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let oldView = try page.webView, oldCoordinator = try page.coordinator
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        let webView = try page.webView
        XCTAssertNotIdentical(webView, oldView)
        oldCoordinator.webViewWebContentProcessDidTerminate(oldView)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertIdentical(try page.webView, webView)
    }

    func testOnlyTheLastMinuteCounts() {
        let start = ContinuousClock.now
        var ends = ProcessEnds()
        for (second, pages) in [(0, 1), (30, 2), (59, 3), (61, 4), (62, 4), (200, 4)] {
            ends.add(at: start + .seconds(second))
            XCTAssertEqual(ends.pages, pages, "\(second)")
        }
        ends.startAgain(hasNewPage: false) // Only this ends the wait after too many.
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
        let link = folder.appendingPathComponent("other.md").absoluteString
        try await page.wait(until: """
            (link => link?.textContent === '\(text)' && link.href === '\(link)')(document.querySelector('#content a'))
              && document.querySelector('#content img').naturalWidth === \(folder == old ? 10 : 20)
            """, timeout: 30, line: line)
    }
}
