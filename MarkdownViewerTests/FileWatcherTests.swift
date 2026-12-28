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

        try FileManager.default.removeItem(at: file)
        try await Task.sleep(nanoseconds: 1_000_000_000) // Several checks find nothing.
        XCTAssertEqual(seen.last, "a")
        try write("a new file")
        try await wait { seen.last == "a new file" }
        try write("an edit of it")
        try await wait { seen.last == "an edit of it" }

        let aside = folder.appendingPathExtension("old")
        try FileManager.default.moveItem(at: folder, to: aside)
        defer { try? FileManager.default.removeItem(at: aside) }
        try await Task.sleep(nanoseconds: 1_000_000_000)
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
        var reports = 0, reads = 0
        watcher.openFile = { path in
            reads += 1
            return OpenFile(path: path)
        }
        watcher.start(url: file, interval: 3600) { _ in reports += 1 }
        for text in ["two", "three", "four"] {
            try write(text)
            for _ in 1...3 { watcher.check() }
        }
        XCTAssertEqual(reads, 1, "Nothing is read while a report waits")
        await reportsAreDone()
        XCTAssertEqual(reports, 1)
        await check(watcher, times: 2)
        XCTAssertEqual(reports, 2, "The file has changed since the first report was due")

        try write("the last text")
        for _ in 1...2 { watcher.check() }
        try write("")
        for _ in 1...9 { watcher.check() }
        await reportsAreDone()
        await check(watcher, times: 8)
        XCTAssertEqual(reports, 3, "The checks made while a report waited do not count")
        await check(watcher, times: 1)
        XCTAssertEqual(reports, 4)
    }

    func testAFileThatCannotBeOpenedOrReadIsTriedAgain() async throws {
        let watcher = FileWatcher()
        var seen: [String] = [], attempts = 0
        watcher.openFile = { path in
            attempts += 1
            var opened = OpenFile(path: path)
            if attempts == 2 { opened?.read = { nil } }
            return attempts == 1 ? nil : opened
        }
        watcher.start(url: file, interval: 3600) { seen.append(String(decoding: $0, as: UTF8.self)) }
        await check(watcher, times: 3)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(seen, [])
        await check(watcher, times: 1)
        XCTAssertEqual(seen, ["one"])
    }

    /// What the watcher shows if the file is changed at the moment it is opened.
    private func seen(after change: @escaping () throws -> Void, beforeOpening: Bool, checks: Int) async throws -> [[String]] {
        try write("one")
        let watcher = FileWatcher()
        var seen: [String] = [], isFirst = true
        watcher.openFile = { path in
            defer { isFirst = false }
            if isFirst && beforeOpening { try? change() }
            let opened = OpenFile(path: path)
            if isFirst && !beforeOpening { try? change() }
            return opened
        }
        watcher.start(url: file, interval: 3600) { seen.append(String(decoding: $0, as: UTF8.self)) }
        await check(watcher, times: 2)
        let atOnce = seen
        await check(watcher, times: checks)
        return [atOnce, seen]
    }

    func testOnlyTheVersionThatWasCheckedIsShown() async throws {
        let replace = { try Data("another".utf8).write(to: self.file, options: .atomic) }
        let replacedBefore = try await seen(after: replace, beforeOpening: true, checks: 2)
        XCTAssertEqual(replacedBefore, [[], ["another"]])
        let replacedAfter = try await seen(after: replace, beforeOpening: false, checks: 2)
        XCTAssertEqual(replacedAfter, [["one"], ["one", "another"]], "It reads the file that it has opened")
        let empty = { try Data().write(to: self.file) }
        let emptiedAfter = try await seen(after: empty, beforeOpening: false, checks: 8)
        XCTAssertEqual(emptiedAfter, [[], []], "An empty file has to wait")
    }

    func testAFileThatKeepsChangingIsShownAtTheThirdCheck() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append(String(decoding: $0, as: UTF8.self)) }
        for text in ["1", "12", "123", "1234"] {
            try write(text)
            await check(watcher, times: 1)
        }
        XCTAssertEqual(seen, ["123"])
    }

    func testAnEmptyFileIsShownAfterTheNinthCheck() async throws {
        let watcher = FileWatcher()
        var seen: [Data] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        try write("")
        await check(watcher, times: 8)
        XCTAssertEqual(seen, [Data("one".utf8)])
        await check(watcher, times: 1)
        XCTAssertEqual(seen, [Data("one".utf8), Data()])
    }

    func testAFileThatWasEmptyDuringTheReadIsNotRead() throws {
        let emptiedAfter = try XCTUnwrap(OpenFile(path: file.path, didRead: { self.overwrite("") }))
        XCTAssertNil(emptiedAfter.read())
        try write("one")
        let filledAgain = try XCTUnwrap(OpenFile(path: file.path, didRead: { self.overwrite("two") }))
        try write("")
        XCTAssertNil(filledAgain.read())
        try write("")
        let filledAfter = try XCTUnwrap(OpenFile(path: file.path, didRead: { self.overwrite("two") }))
        XCTAssertNil(filledAfter.read())
    }

    /// Otherwise reading would not end while a program writes faster than that.
    func testAGrowingFileIsReadUpToTheSizeItHad() throws {
        let opened = try XCTUnwrap(OpenFile(path: file.path))
        try write("one and more")
        XCTAssertEqual(opened.read(), Data("one".utf8))
    }

    func testAnOpenFileStaysTheSameWhateverHappensAtItsPath() throws {
        for replacement in [nil, "", "another file"] {
            try write("one")
            let opened = try XCTUnwrap(OpenFile(path: file.path))
            XCTAssertEqual(opened.version, FileVersion(path: file.path))
            try FileManager.default.removeItem(at: file)
            if let replacement { try write(replacement) }
            XCTAssertEqual(opened.read(), Data("one".utf8), replacement ?? "removed")
            XCTAssertNotEqual(opened.version, FileVersion(path: file.path))
        }

        let version = FileVersion(path: file.path), aside = folder.appendingPathExtension("old")
        defer { try? FileManager.default.removeItem(at: aside) }
        let opened = OpenFile(path: file.path, didOpen: { XCTAssertEqual(rename(self.folder.path, aside.path), 0) })
        XCTAssertNotNil(version)
        XCTAssertEqual(opened?.version, version, "The version is that of the open file")
    }

    func testOnlyFilesAreOpened() async {
        XCTAssertNil(OpenFile(path: folder.path))
        let pipe = folder.appendingPathComponent("pipe").path
        XCTAssertEqual(mkfifo(pipe, 0o600), 0)
        XCTAssertNil(FileVersion(path: pipe))
        // This must not wait for someone to write to the pipe.
        let refused = expectation(description: "The pipe is refused")
        DispatchQueue.global().async { if OpenFile(path: pipe) == nil { refused.fulfill() } }
        await fulfillment(of: [refused], timeout: 30)
        close(open(pipe, O_WRONLY | O_NONBLOCK)) // ends the wait if there is one
    }

    func testTheViewFollowsItsDocumentAndFile() async throws {
        let first = MarkdownDocument(), second = MarkdownDocument(), watcher = FileWatcher()
        let page = PageHost(ContentView(document: first, fileURL: file, watcher: watcher))
        try await wait { first.text == "one" }
        // SwiftUI can replace the document object of a window.
        page.update(ContentView(document: second, fileURL: file))
        try write("two")
        try await wait { second.text == "two" }
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'two'")
        XCTAssertEqual(first.text, "one")

        let oldWatch = try XCTUnwrap(watcher.watch)
        let other = folder.appendingPathComponent("b.md")
        try Data("other".utf8).write(to: other)
        page.update(ContentView(document: second, fileURL: other))
        try await wait { second.text == "other" }
        try write("three")
        for _ in 1...5 {
            oldWatch.checkNow()
            await reportsAreDone()
        }
        XCTAssertEqual([first.text, second.text], ["one", "other"])

        let lastWatch = try XCTUnwrap(watcher.watch)
        page.update(ContentView(document: second, fileURL: nil))
        try await wait { watcher.watch == nil }
        try Data("changed".utf8).write(to: other)
        for _ in 1...5 {
            lastWatch.checkNow()
            await reportsAreDone()
        }
        XCTAssertEqual(second.text, "other")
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

    private func overwrite(_ text: String) {
        do { try write(text) } catch { XCTFail("\(error)") }
    }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: file) }

    private func wait(line: UInt = #line, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out", line: line) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
