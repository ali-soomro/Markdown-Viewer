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
        watcher.start(url: file) { seen.append(String(decoding: $0, as: UTF8.self)) }
        try await wait { seen.last == "one" }
        try write("a longer text")
        try await wait { seen.last == "a longer text" }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 1)
        try handle.close()
        try await wait { seen.last == "a" }

        let aside = folder.appendingPathExtension("old")
        try FileManager.default.moveItem(at: folder, to: aside)
        defer { try? FileManager.default.removeItem(at: aside) }
        try await Task.sleep(nanoseconds: 1_000_000_000) // Several checks find nothing.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("in a new folder")
        try await wait { seen.last == "in a new folder" }
    }

    // The tests below make each check themselves.

    func testAFolderThatIsReplacedSlowlyIsNoProblem() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file, interval: 3600) { _ in reports += 1 }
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
        watcher.start(url: file, interval: 3600) { _ in first += 1 }
        for _ in 1...2 { watcher.check() }
        watcher.start(url: file, interval: 3600) { _ in second += 1 }
        await reportsAreDone()
        await check(watcher, times: 2)
        XCTAssertEqual([first, second], [0, 1])

        try write("three")
        for _ in 1...2 { watcher.check() }
        watcher.stop()
        await reportsAreDone()
        XCTAssertEqual([first, second], [0, 1])
    }

    func testOnlyOneReportWaitsForABusyMainQueue() async throws {
        let watcher = FileWatcher()
        var reports = 0
        watcher.start(url: file, interval: 3600) { _ in reports += 1 }
        for text in ["two", "three", "four"] {
            try write(text)
            for _ in 1...3 { watcher.check() }
        }
        await reportsAreDone()
        XCTAssertEqual(reports, 1)
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 2, "The file has changed since the first report was due")
    }

    func testAFileThatCannotBeOpenedIsTriedAgain() async throws {
        let watcher = FileWatcher()
        var seen: [String] = [], attempts = 0
        watcher.openFile = { path in
            attempts += 1
            return attempts > 1 ? OpenFile(path: path) : nil
        }
        watcher.start(url: file, interval: 3600) { seen.append(String(decoding: $0, as: UTF8.self)) }
        await check(watcher, times: 2)
        XCTAssertEqual(seen, [])
        await check(watcher, times: 1)
        XCTAssertEqual(seen, ["one"])
    }

    func testAFileThatChangesJustBeforeOrAfterItIsOpenedHasToSettleFirst() async throws {
        for text in ["", "three"] {
            try write("one")
            let watcher = FileWatcher()
            var seen: [String] = [], isFirst = true
            watcher.openFile = { path in
                defer { isFirst = false }
                // Emptied after it was opened, or another file before that.
                let opened = text.isEmpty ? OpenFile(path: path) : nil
                if isFirst { try? Data(text.utf8).write(to: self.file, options: text.isEmpty ? [] : .atomic) }
                return opened ?? OpenFile(path: path)
            }
            watcher.start(url: file, interval: 3600) { seen.append(String(decoding: $0, as: UTF8.self)) }
            await check(watcher, times: 2)
            XCTAssertEqual(seen, [], "'\(text)' was shown at once")
            await check(watcher, times: text.isEmpty ? 9 : 2)
            XCTAssertEqual(seen, [text])
        }
    }

    func testAnOpenFileStaysTheSameWhateverHappensAtItsPath() throws {
        let opened = try XCTUnwrap(OpenFile(path: file.path))
        XCTAssertEqual(opened.version, FileVersion(path: file.path))
        try FileManager.default.removeItem(at: file)
        try write("another file")
        XCTAssertEqual(opened.read(), Data("one".utf8))
        XCTAssertNotEqual(opened.version, FileVersion(path: file.path))
    }

    func testOnlyFilesAreOpened() throws {
        XCTAssertNil(OpenFile(path: folder.path))
        let pipe = folder.appendingPathComponent("pipe").path
        XCTAssertEqual(mkfifo(pipe, 0o600), 0)
        XCTAssertNil(OpenFile(path: pipe)) // This must not wait for someone to write to it.
        XCTAssertNil(FileVersion(path: pipe))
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
            other.start(url: file) { _ in isNoticed = true }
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
