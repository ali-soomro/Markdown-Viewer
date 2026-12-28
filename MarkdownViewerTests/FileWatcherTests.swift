import XCTest

/// Real files. ReloadRuleTests checks when exactly a change counts.
@MainActor
final class FileWatcherTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("a.md") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("one")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testNoticesEveryKindOfChange() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        var isFirstCalled = false
        watcher.start(url: file) { isFirstCalled = true; return true }
        watcher.start(url: file) {
            guard let text = try? String(contentsOf: self.file, encoding: .utf8) else { return false }
            seen.append(text)
            return true
        }
        try await wait { seen.last == "one" }

        try write("a longer text")
        try await wait { seen.last == "a longer text" }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 1)
        try handle.close()
        try await wait { seen.last == "a" }

        // Replaced slowly, so that several checks find nothing there.
        let aside = folder.appendingPathExtension("old")
        try FileManager.default.moveItem(at: folder, to: aside)
        defer { try? FileManager.default.removeItem(at: aside) }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("in a new folder")
        try await wait { seen.last == "in a new folder" }
        XCTAssertFalse(seen.contains(""))
        XCTAssertFalse(isFirstCalled, "Starting again ends the first watch")
    }

    func testReportsNothingAfterStop() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file) { reports += 1; return true }
        let timer = try XCTUnwrap(watcher.timer)
        Thread.sleep(forTimeInterval: 1) // This keeps the main queue busy, so the first report is waiting in it.
        watcher.stop()
        XCTAssertTrue(timer.isCancelled)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(reports, 0)
    }

    func testReportsOnlyOnceAfterTheMainQueueWasBusy() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file) { reports += 1; return true }
        for text in ["two", "three", "four", "five", "six", "seven", "eight"] {
            try write(text)
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertEqual(reports, 0)
        try await wait { reports > 0 }
        XCTAssertEqual(reports, 1)
    }

    func testTheViewFollowsItsDocumentAndFile() async throws {
        let first = MarkdownDocument(), second = MarkdownDocument()
        let page = PageHost(ContentView(document: first, fileURL: file))
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'one'")
        // SwiftUI can replace the document object of a window.
        page.update(ContentView(document: second, fileURL: file))
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'one'")
        try write("two")
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'two'")
        XCTAssertEqual(first.text, "one")

        page.update(ContentView(document: second, fileURL: nil))
        try write("three")
        // An old watch would need two checks. Five new ones, one after the other, take longer than that.
        for _ in 1...5 {
            var isNoticed = false
            let other = FileWatcher()
            other.start(url: file) { isNoticed = true; return true }
            try await wait { isNoticed }
        }
        XCTAssertEqual(second.text, "two")
    }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: file) }

    private func wait(line: UInt = #line, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out", line: line) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
