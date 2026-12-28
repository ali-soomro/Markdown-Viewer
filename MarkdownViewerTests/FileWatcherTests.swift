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
    }

    // The tests below make each check themselves.

    func testAFolderThatIsReplacedSlowlyIsNoProblem() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file, interval: 3600) { reports += 1; return true }
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 1)
        let aside = folder.appendingPathExtension("old")
        try FileManager.default.moveItem(at: folder, to: aside)
        defer { try? FileManager.default.removeItem(at: aside) }
        await check(watcher, times: 20)
        XCTAssertEqual(reports, 1)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("two")
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 2)
    }

    func testAWaitingReportIsDroppedByStopAndByANewStart() async throws {
        let watcher = FileWatcher()
        var first = 0, second = 0
        watcher.start(url: file, interval: 3600) { first += 1; return true }
        for _ in 1...2 { watcher.check() }
        watcher.start(url: file, interval: 3600) { second += 1; return true }
        await reportsAreDone()
        await check(watcher, times: 2)
        XCTAssertEqual([first, second], [0, 1])

        try write("two")
        for _ in 1...2 { watcher.check() }
        watcher.stop()
        await reportsAreDone()
        XCTAssertEqual([first, second], [0, 1])
    }

    func testOnlyOneReportWaitsForABusyMainQueue() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file, interval: 3600) { reports += 1; return true }
        for text in ["two", "three", "four"] {
            try write(text)
            for _ in 1...3 { watcher.check() }
        }
        await reportsAreDone()
        XCTAssertEqual(reports, 1)
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 2, "The file has changed since the first report was due")
    }

    func testAReportThatCouldNotReadTheFileIsRepeated() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file, interval: 3600) {
            reports += 1
            return reports > 1
        }
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 1)
        await check(watcher, times: 20)
        XCTAssertEqual(reports, 2)
    }

    func testAReportThatReadAnotherFileIsRepeated() async throws {
        let watcher = FileWatcher()
        let aside = folder.appendingPathExtension("old")
        var reports = 0
        watcher.start(url: file, interval: 3600) {
            reports += 1
            // Another folder is there for a moment. Moving a folder leaves the times of its files alone.
            if reports == 1 { try? FileManager.default.moveItem(at: self.folder, to: aside) }
            return true
        }
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 1)
        try FileManager.default.moveItem(at: aside, to: folder)
        await check(watcher, times: 20)
        XCTAssertEqual(reports, 2)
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

    private func check(_ watcher: FileWatcher, times: Int) async {
        for _ in 1...times {
            watcher.check()
            await reportsAreDone()
        }
    }

    private func reportsAreDone() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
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
