import SwiftUI
import WebKit
import XCTest

/// The document gets a new page when it moves to another folder, and when WebKit's process for the page ends.
@MainActor
final class PageRecoveryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("move \(UUID().uuidString)", isDirectory: true)
    private var old: URL { root.appendingPathComponent("old", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("new", isDirectory: true) }

    private let document = MarkdownDocument()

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

    func testTheKeysStillReachTheNewPage() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let webView = try page.webView, window = try XCTUnwrap(webView.window)
        XCTAssertTrue(window.makeFirstResponder(webView))
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        XCTAssertNotIdentical(try page.webView, webView)
        for _ in 0..<500 where try window.firstResponder !== page.webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertIdentical(window.firstResponder, try page.webView)
    }

    func testAnEditOrANewNameKeepsThePage() async throws {
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        let webView = try page.webView
        update(page, to: "before", in: old, name: "b.md")
        update(page, to: "after", in: old, name: "b.md")
        try await waitUntilShown("after", from: old, on: page)
        XCTAssertIdentical(try page.webView, webView)
    }

    func testTheDocumentComesBackWhenTheProcessEnds() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let id = try XCTUnwrap(try page.webView.value(forKey: "_webProcessIdentifier") as? Int32)
        guard id > 0, kill(id, SIGKILL) == 0 else { throw POSIXError(.ESRCH) } // the process of this test's own page
        try await waitForAnother(than: try page.webView, on: page)
        try await waitUntilShown("text", from: old, on: page)
    }

    /// Without real processes, because that could take more than a minute on a busy computer.
    func testAfterTheFourthEndOnlyAnEditBringsTheDocumentBack() async throws {
        let page = open("caf\u{E9}", in: old)
        for edit in ["cafe\u{301}", "last"] {
            for _ in 1...3 {
                let webView = try page.webView
                try page.coordinator.webViewWebContentProcessDidTerminate(webView)
                try await waitForAnother(than: webView, on: page)
            }
            let webView = try page.webView
            try page.coordinator.webViewWebContentProcessDidTerminate(webView)
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertIdentical(try page.webView, webView, "It should not be tried a fourth time")
            update(page, to: edit, in: old)
            try await waitForAnother(than: webView, on: page)
            try await waitUntilShown(edit, from: old, on: page)
        }
    }

    func testOnlyTheLastMinuteCounts() {
        let start = ContinuousClock.now
        var ends = ProcessEnds()
        for (second, pages) in [(0, 1), (30, 2), (59, 3), (61, 4), (62, 4), (89, 4), (123, 5)] {
            ends.add(at: start + .seconds(second))
            XCTAssertEqual(ends.pages, pages, "\(second)")
        }
    }

    private func markdown(_ text: String) -> String { "[\(text)](other.md) ![](a.png)" }

    private func open(_ text: String, in folder: URL) -> PageHost {
        document.text = markdown(text)
        return PageHost(ContentView(document: document, fileURL: folder.appendingPathComponent("a.md")))
    }

    private func update(_ page: PageHost, to text: String, in folder: URL, name: String = "a.md") {
        document.text = markdown(text)
        page.update(ContentView(document: document, fileURL: folder.appendingPathComponent(name)))
    }

    private func waitUntilShown(_ text: String, from folder: URL, on page: PageHost, line: UInt = #line) async throws {
        let link = folder.appendingPathComponent("other.md").absoluteString
        try await page.wait(until: """
            (link => link?.textContent === '\(text)' && link.href === '\(link)')(document.querySelector('#content a'))
              && document.querySelector('#content img').naturalWidth === \(folder == old ? 10 : 20)
            """, timeout: 30, line: line)
    }

    private func waitForAnother(than webView: WKWebView, on page: PageHost, line: UInt = #line) async throws {
        for _ in 0..<1500 {
            if let new = try? page.webView, new !== webView { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("There should be a new page", line: line)
    }
}
