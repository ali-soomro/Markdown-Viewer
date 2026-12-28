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

    func testNoticesChangesByItself() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file) { seen.append($0) }
        try await wait { seen.last == "one" }
        try write("a longer text")
        try await wait { seen.last == "a longer text" }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 1)
        try handle.close()
        try await wait { seen.last == "a" }
        let old = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
        try write("b") // of the same size
        try await wait { seen.last == "b" }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int, old, "The same file")
    }

    func testNoticesByItselfThatAFileOrFolderIsBack() async throws {
        for replaced in [file, folder] {
            try write("one")
            let watcher = FileWatcher()
            let isMissing = expectation(description: "Six checks find no file, which takes more than a second")
            isMissing.expectedFulfillmentCount = 6
            isMissing.assertForOverFulfill = false
            watcher.steps.look = { path in
                let version = FileVersion(path: path)
                if version == nil { isMissing.fulfill() }
                return version
            }
            var seen: [String] = []
            watcher.start(url: file) { seen.append($0) }
            try await wait { seen.last == "one" }
            let aside = folder.appendingPathExtension("old")
            try FileManager.default.moveItem(at: replaced, to: aside)
            defer { try? FileManager.default.removeItem(at: aside) }
            await fulfillment(of: [isMissing], timeout: 20)
            XCTAssertEqual(seen.last, "one")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for text in ["a new file", "an edit of it"] {
                try write(text)
                try await wait { seen.last == text }
            }
        }
    }

    /// How punctual a timer is depends on the computer, so this reads what it was told. Only its description has that, in
    /// the units of the computer's clock, once the queue has started it. Other tests show that it works.
    func testChecksFourTimesASecond() throws {
        let quarter = ticks(in: 0.25)
        let before = mach_absolute_time()
        let watcher = FileWatcher()
        watcher.start(url: file) { _ in }
        watcher.check()
        let description = try XCTUnwrap((watcher.watch?.timer as? NSObject)?.debugDescription)
        let now = mach_absolute_time()
        func number(_ name: String) throws -> UInt64 {
            let start = try XCTUnwrap(description.range(of: " \(name) = 0x", options: .backwards), description)
            return try XCTUnwrap(UInt64(description[start.upperBound...].prefix(while: \.isHexDigit), radix: 16))
        }
        XCTAssertEqual(try number("interval"), quarter)
        XCTAssertGreaterThanOrEqual(try number("deadline"), before + quarter)
        XCTAssertLessThanOrEqual(try number("deadline"), now + quarter)
    }

    private func ticks(in seconds: Double) -> UInt64 {
        var clock = mach_timebase_info()
        mach_timebase_info(&clock)
        return UInt64(seconds * 1e9) * UInt64(clock.denom) / UInt64(clock.numer)
    }

    /// Looking at a file on a network volume that does not answer can take for ever. Here it takes 40 seconds.
    func testAWatchThatIsStuckDoesNotStopTheNextOne() async throws {
        let watcher = FileWatcher()
        let isStuck = expectation(description: "The first watch looks at the file")
        isStuck.assertForOverFulfill = false
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        watcher.steps.look = { _ in
            isStuck.fulfill()
            _ = answer.wait(timeout: .now() + 40)
            return nil
        }
        var seen: [String] = []
        watcher.start(url: file) { _ in XCTFail("This watch has ended") }
        await fulfillment(of: [isStuck], timeout: 20)
        let start = ContinuousClock.now
        watcher.steps = FileWatcher.Steps()
        watcher.start(url: file) { seen.append($0) }
        try await wait { seen == ["one"] }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(30))
    }

    func testOnlyTheReportIsOnTheMainThread() async throws {
        let watcher = FileWatcher()
        var steps: [String] = [] // only used by the checks, until the first report
        var isReported = false
        func note(_ step: String) { steps.append(step + (Thread.isMainThread ? " on the main thread" : "")) }
        watcher.steps.look = { path in
            note("look")
            return FileVersion(path: path)
        }
        watcher.steps.open = { path in
            note("open")
            var opened = OpenFile(path: path)
            let read = opened?.read
            opened?.read = {
                note("read")
                return read?()
            }
            return opened
        }
        watcher.steps.decode = { data in
            note("decode")
            return TextDecoder.decode(data)
        }
        watcher.start(url: file) { _ in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(steps, ["look", "look", "open", "read", "decode"])
            isReported = true
            watcher.stop()
        }
        try await wait { isReported }
    }

    func testAFileThatIsNotThereYetIsShownWhenItComes() async throws {
        try FileManager.default.removeItem(at: file)
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 20)
        for text in ["one", "another"] {
            try write(text)
            await check(watcher, times: 2)
        }
        XCTAssertEqual(seen, ["one", "another"])
    }

    // The tests below make each check themselves.

    func testAFileOrFolderThatIsReplacedSlowlyIsNoProblem() async throws {
        for replaced in [file, folder] {
            try write("one")
            let watcher = FileWatcher()
            var seen: [String] = []
            watcher.start(url: file, interval: 3600) { seen.append($0) }
            await check(watcher, times: 2)
            let aside = folder.appendingPathExtension("old")
            try FileManager.default.moveItem(at: replaced, to: aside)
            defer { try? FileManager.default.removeItem(at: aside) }
            await check(watcher, times: 20)
            XCTAssertEqual(seen, ["one"])
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for text in ["two", "three"] {
                try write(text)
                await check(watcher, times: 2)
            }
            XCTAssertEqual(seen, ["one", "two", "three"])
        }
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
        var reports = 0, looks = 0
        watcher.steps.look = { path in
            looks += 1
            return FileVersion(path: path)
        }
        watcher.start(url: file, interval: 3600) { _ in reports += 1 }
        for text in ["two", "three", "four"] {
            try write(text)
            for _ in 1...3 { watcher.check() }
        }
        XCTAssertEqual(looks, 2, "Nobody looks at the file while a report waits")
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
        watcher.steps.open = { path in
            attempts += 1
            var opened = OpenFile(path: path)
            if attempts == 2 { opened?.read = { nil } }
            return attempts == 1 ? nil : opened
        }
        watcher.start(url: file, interval: 3600) { seen.append($0) }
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
        watcher.steps.open = { path in
            defer { isFirst = false }
            if isFirst && beforeOpening { try? change() }
            let opened = OpenFile(path: path)
            if isFirst && !beforeOpening { try? change() }
            return opened
        }
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        let atOnce = seen
        await check(watcher, times: checks)
        return [atOnce, seen]
    }

    func testOnlyTheVersionThatWasCheckedIsShown() async throws {
        let replace = { try Data("two".utf8).write(to: self.file, options: .atomic) }
        let replacedBefore = try await seen(after: replace, beforeOpening: true, checks: 2)
        XCTAssertEqual(replacedBefore, [[], ["two"]])
        let replacedAfter = try await seen(after: replace, beforeOpening: false, checks: 2)
        XCTAssertEqual(replacedAfter, [["one"], ["one", "two"]], "It reads the file that it has opened")
        let rewritten = try await seen(after: { try self.write("a longer text") }, beforeOpening: true, checks: 2)
        XCTAssertEqual(rewritten, [[], ["a longer text"]], "The same file, but another version of it")
        let sameSize = {
            try self.write("two")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: self.file.path)
        }
        let changed = try await seen(after: sameSize, beforeOpening: true, checks: 2)
        XCTAssertEqual(changed, [[], ["two"]], "Also if only its times tell")
        let empty = { try Data().write(to: self.file) }
        let emptiedAfter = try await seen(after: empty, beforeOpening: false, checks: 8)
        XCTAssertEqual(emptiedAfter, [[], []], "An empty file has to wait")
        let shownEmpty = try await seen(after: empty, beforeOpening: false, checks: 9)
        XCTAssertEqual(shownEmpty, [[], [""]])
    }

    func testAFileThatKeepsChangingIsShownAtEveryThirdCheck() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        for text in ["1", "12", "123", "1234", "12345", "123456"] {
            try write(text)
            await check(watcher, times: 1)
        }
        XCTAssertEqual(seen, ["one", "123", "123456"])
    }

    func testOtherEncodingsAreDecoded() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        for bytes: [UInt8] in [[0xFF, 0xFE, 0xE9, 0], [0x63, 0x61, 0x66, 0xE9, 0x73]] {
            try Data(bytes).write(to: file)
            await check(watcher, times: 2)
        }
        XCTAssertEqual(seen, ["é", "cafés"])
    }

    /// As on a volume that stores times in whole seconds, if a file is edited twice within one.
    func testAnEditThatLooksLikeNoneIsShownAtTheTenthCheck() async throws {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 3
        let version = FileVersion(file: info)
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.steps.look = { _ in version }
        watcher.steps.open = { path in
            var opened = OpenFile(path: path)
            if let version { opened?.version = version }
            return opened
        }
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        try write("two")
        await check(watcher, times: 9)
        XCTAssertEqual(seen, ["one"])
        await check(watcher, times: 1)
        XCTAssertEqual(seen, ["one", "two"])
    }

    func testAnEmptyFileIsShownAfterTheNinthCheck() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        try write("")
        await check(watcher, times: 8)
        XCTAssertEqual(seen, ["one"])
        await check(watcher, times: 1)
        XCTAssertEqual(seen, ["one", ""])
        try write("two")
        await check(watcher, times: 2)
        XCTAssertEqual(seen, ["one", "", "two"])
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

        let aside = folder.appendingPathExtension("old")
        defer { try? FileManager.default.removeItem(at: aside) }
        try write("one")
        let opened = OpenFile(path: file.path, didOpen: {
            self.overwrite("another text")
            XCTAssertEqual(rename(self.folder.path, aside.path), 0)
        })
        XCTAssertEqual(opened?.version.size, 12, "The version is that of the open file")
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
        // SwiftUI can replace the document object of a window. Nothing else changes here.
        second.text = "one"
        page.update(ContentView(document: second, fileURL: file))
        try write("two")
        try await wait { second.text == "two" }
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'two'")
        try write("two and more")
        try await wait { second.text == "two and more" }
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'two and more'", timeout: 20)
        XCTAssertEqual(first.text, "one")

        let oldWatch = try XCTUnwrap(watcher.watch)
        let other = folder.appendingPathComponent("b.md")
        try Data("other".utf8).write(to: other)
        page.update(ContentView(document: second, fileURL: other))
        try await wait { second.text == "other" }
        try Data("other, edited".utf8).write(to: other)
        try await wait { second.text == "other, edited" }
        try write("three")
        for _ in 1...5 {
            oldWatch.checkNow()
            await reportsAreDone()
        }
        XCTAssertEqual([first.text, second.text], ["one", "other, edited"])

        let lastWatch = try XCTUnwrap(watcher.watch)
        page.update(ContentView(document: second, fileURL: nil))
        try await wait { watcher.watch == nil }
        try Data("changed".utf8).write(to: other)
        for _ in 1...5 {
            lastWatch.checkNow()
            await reportsAreDone()
        }
        XCTAssertEqual(second.text, "other, edited")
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
