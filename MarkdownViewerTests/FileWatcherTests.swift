import SwiftUI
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

    /// A busy computer can make checks late, so this has a wide range and tries again.
    func testChecksAboutFourTimesASecond() async throws {
        for _ in 1...20 {
            let watcher = FileWatcher()
            let lock = NSLock()
            var times = [ContinuousClock.now]
            watcher.steps.look = { _ in
                lock.withLock { times.append(ContinuousClock.now) }
                return nil // Without a file there are no reports, which checks have to wait for.
            }
            watcher.start(url: file) { _ in }
            try await Task.sleep(nanoseconds: 2_000_000_000)
            watcher.stop()
            let firstSix = lock.withLock { times.prefix(6) }
            let waits = zip(firstSix, firstSix.dropFirst()).map { $1 - $0 }
            if waits.count == 5 && waits.allSatisfy({ (.milliseconds(150)...(.milliseconds(400))).contains($0) }) { return }
        }
        XCTFail("The checks never came in time")
    }

    /// A network volume that does not answer can stop any of these steps for ever. Here it takes 40 seconds.
    func testAWatchThatIsStuckDoesNotStopTheNextOneAndReportsNothingLater() async throws {
        for step in ["look", "open", "read", "decode", "compare"] {
            try write("one")
            let watcher = FileWatcher()
            let isStuck = expectation(description: "The first watch is stuck at: \(step)")
            isStuck.assertForOverFulfill = false
            let answer = DispatchSemaphore(value: 0), lock = NSLock()
            var hasGoneOn = false, taken: [String] = []
            defer { answer.signal() }
            func wait(at name: String) {
                let looks = lock.withLock {
                    taken.append(name)
                    return taken.filter { $0 == "look" }.count
                }
                // Only the second look finds that the file stays the same, and the next step would follow.
                guard name == step, step != "look" || looks == 2 else { return }
                isStuck.fulfill()
                _ = answer.wait(timeout: .now() + 40)
                lock.withLock { hasGoneOn = true }
            }
            watcher.steps.look = { path in
                wait(at: "look")
                return FileVersion(path: path)
            }
            watcher.steps.open = { path in
                wait(at: "open")
                var opened = OpenFile(path: path)
                let read = opened?.read
                opened?.read = {
                    wait(at: "read")
                    return read?()
                }
                return opened
            }
            watcher.steps.decode = { _ in
                wait(at: "decode")
                return "late"
            }
            watcher.steps.isSame = { _, _ in
                wait(at: "compare")
                return false
            }
            var seen: [String] = []
            watcher.start(url: file, shown: "before") { seen.append($0) }
            await fulfillment(of: [isStuck], timeout: 20)
            let stuck = try XCTUnwrap(watcher.watch)
            watcher.steps = FileWatcher.Steps()
            watcher.start(url: file, shown: "before") { seen.append($0) }
            XCTAssertNil(stuck.shown, "The text can be long, and the first watch may stay for ever")
            try await self.wait { seen == ["one"] }
            guard lock.withLock({ !hasGoneOn }) else { return XCTFail("The first watch should still be stuck at: \(step)") }
            let steps = lock.withLock { taken }

            for _ in 1...3 { answer.signal() }
            for _ in 1...2 { stuck.checkNow() } // Even if it goes on, nobody hears of it.
            await reportsAreDone()
            XCTAssertEqual(seen, ["one"], step)
            XCTAssertNil(stuck.shown, step)
            XCTAssertEqual(lock.withLock { taken }, steps, "It should not go on to another step after: \(step)")
            try write("an edit")
            try await self.wait { seen == ["one", "an edit"] }
        }
    }

    func testTheShownTextIsNotReported() async throws {
        let watcher = FileWatcher()
        var seen: [String] = [], decoded: [String] = []
        watcher.steps.decode = { data in
            decoded.append(TextDecoder.decode(data))
            return decoded.last ?? ""
        }
        watcher.start(url: file, shown: "one", interval: 3600) { seen.append($0) }
        await check(watcher, times: 3)
        XCTAssertEqual(seen, [])
        for text in ["another", "another", "one"] {
            try Data(text.utf8).write(to: file, options: .atomic) // This is always another file.
            await check(watcher, times: 3)
        }
        XCTAssertEqual(decoded, ["one", "another", "another", "one"])
        XCTAssertEqual(seen, ["another", "one"])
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
        watcher.steps.isSame = { new, shown in
            note("compare")
            return new.hasSameScalars(as: shown)
        }
        watcher.start(url: file, shown: "old") { _ in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(steps, ["look", "look", "open", "read", "decode", "compare"])
            isReported = true
            watcher.stop()
        }
        try await wait { isReported }
    }

    func testAFileThatIsNotThereYetIsShownWhenItComes() async throws {
        try FileManager.default.removeItem(at: file)
        let watcher = FileWatcher()
        let isMissing = expectation(description: "A check finds no file")
        isMissing.assertForOverFulfill = false
        watcher.steps.look = { path in
            let version = FileVersion(path: path)
            if version == nil { isMissing.fulfill() }
            return version
        }
        var seen: [String] = []
        watcher.start(url: file) { seen.append($0) }
        await fulfillment(of: [isMissing], timeout: 20)
        for text in ["one", "another"] {
            try write(text)
            try await wait { seen.last == text }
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

    func testAFolderThatIsReplacedBetweenTwoChecksIsNoticed() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        let aside = folder.appendingPathExtension("old"), new = folder.appendingPathExtension("new")
        defer { for url in [aside, new] { try? FileManager.default.removeItem(at: url) } }
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false)
        try Data("two".utf8).write(to: new.appendingPathComponent("a.md"))
        try FileManager.default.moveItem(at: folder, to: aside)
        try FileManager.default.moveItem(at: new, to: folder)
        await check(watcher, times: 2)
        try write("three")
        await check(watcher, times: 2)
        XCTAssertEqual(seen, ["one", "two", "three"])
    }

    func testAWaitingReportIsDroppedByStopANewStartAndTheEndOfTheWatcher() async throws {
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

        var last: FileWatcher? = FileWatcher()
        last?.start(url: file, interval: 3600) { _ in first += 1 }
        for _ in 1...2 { last?.check() }
        last = nil
        await reportsAreDone()
        XCTAssertEqual([first, second], [0, 1])
    }

    func testOnlyOneReportWaitsForABusyMainQueue() async throws {
        let watcher = FileWatcher()
        var reports: [String] = [], looks = 0
        watcher.steps.look = { path in
            looks += 1
            return FileVersion(path: path)
        }
        watcher.start(url: file, interval: 3600) { reports.append($0) }
        for text in ["two", "three", "four"] {
            try write(text)
            for _ in 1...3 { watcher.check() }
        }
        XCTAssertEqual(looks, 2, "Nobody looks at the file while a report waits")
        await reportsAreDone()
        XCTAssertEqual(reports, ["two"])
        await check(watcher, times: 2)
        XCTAssertEqual(reports, ["two", "four"], "The file has changed since the first report was due")

        try write("the last text")
        for _ in 1...2 { watcher.check() }
        try write("")
        for _ in 1...9 { watcher.check() }
        await reportsAreDone()
        await check(watcher, times: 8)
        XCTAssertEqual(reports, ["two", "four", "the last text"], "The checks made while a report waited do not count")
        await check(watcher, times: 1)
        XCTAssertEqual(reports.last, "")
    }

    func testAFileThatCannotBeOpenedOrReadIsTriedAgain() async throws {
        let watcher = FileWatcher(), file = file
        var seen: [String] = [], attempts = 0
        watcher.steps.open = { path in
            attempts += 1
            guard attempts > 1 else { return nil }
            // Without the right to read, that is an error of the system, like that of a volume which is gone.
            return OpenFile(path: path, willRead: { [attempts] in
                guard attempts == 2 else { return }
                let descriptor = Darwin.open(file.path, O_WRONLY)
                XCTAssertEqual(dup2(descriptor, $0.fileDescriptor), $0.fileDescriptor)
                close(descriptor)
            }, didRead: { [attempts] _ in XCTAssertGreaterThan(attempts, 2, "That was an error and not the end of the file") })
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
            var opened = OpenFile(path: path)
            if isFirst && !beforeOpening { try? change() }
            if isFirst && beforeOpening { // Even reading another version could take long.
                opened?.read = {
                    XCTFail("It is not the version that was checked")
                    return nil
                }
            }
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

    /// A program writes every ten milliseconds, so each check finds another version. It only waits while the version of every
    /// third check is opened. A watcher that waits for a pause, or for the same version twice, would report nothing here. A
    /// busy computer can make a pause, so this tries again then.
    func testAFileThatIsWrittenWithoutAPauseIsShownMeanwhile() async throws {
        for _ in 1...30 {
            let (looksAtReports, longestPause) = try await reportsWhileWriting()
            guard longestPause < .milliseconds(40) else { continue }
            return XCTAssertEqual(looksAtReports, [3, 6])
        }
        XCTFail("The writer was never without a pause")
    }

    private func reportsWhileWriting() async throws -> ([Int], Duration) {
        let watcher = FileWatcher(), handle = try FileHandle(forWritingTo: file), condition = NSCondition()
        try handle.seekToEnd() // Each write makes the file longer, so it is another version whatever the time says.
        var writes = 0, writesAtLastLook = 0, looks = 0, isBeingOpened = false, isOver = false
        var lastWrite = ContinuousClock.now, longestPause = Duration.zero
        defer { condition.change { isOver = true } }
        watcher.steps.look = { path in
            condition.change {
                while writes == writesAtLastLook && !isOver { condition.wait() }
                writesAtLastLook = writes
                looks += 1
                isBeingOpened = looks % 3 == 0
                return FileVersion(path: path)
            }
        }
        watcher.steps.open = { path in
            let opened = OpenFile(path: path)
            condition.change { isBeingOpened = false }
            return opened
        }
        DispatchQueue(label: "Writer", qos: .userInteractive).async {
            while condition.change({
                while isBeingOpened && !isOver { condition.wait() }
                guard !isOver else { return false } // The next try has the same file.
                handle.write(Data("x".utf8))
                writes += 1
                longestPause = max(longestPause, ContinuousClock.now - lastWrite)
                lastWrite = ContinuousClock.now
                return true
            }) { usleep(10_000) }
        }
        var looksAtReports: [Int] = []
        watcher.start(url: file) { _ in looksAtReports.append(condition.change { looks }) }
        for _ in 0..<1000 where looksAtReports.count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        return condition.change { (Array(looksAtReports.prefix(2)), max(longestPause, ContinuousClock.now - lastWrite)) }
    }

    func testAFileThatKeepsChangingIsShownAtEveryThirdCheck() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        for text in ["1234", "12345", "123456", "1234567", "12345678", "123456789"] {
            try write(text)
            await check(watcher, times: 1)
        }
        XCTAssertEqual(seen, ["one", "123456", "123456789"])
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

    /// It has only a byte order mark, so it shows nothing but is not empty.
    func testAFileWithOnlyAMarkIsShownAtTheSecondCheck() async throws {
        let watcher = FileWatcher()
        var seen: [String] = []
        watcher.start(url: file, shown: "one", interval: 3600) { seen.append($0) }
        await check(watcher, times: 2)
        try Data([0xEF, 0xBB, 0xBF]).write(to: file, options: .atomic)
        await check(watcher, times: 1)
        XCTAssertEqual(seen, [])
        await check(watcher, times: 1)
        XCTAssertEqual(seen, [""])
    }

    func testANewWatchGivesAnEmptyFileTheFullTimeToo() async throws {
        try write("")
        let watcher = FileWatcher()
        var seen: [String] = []
        for checks in [5, 8] {
            watcher.start(url: file, shown: "old", interval: 3600) { seen.append($0) }
            await check(watcher, times: checks)
            XCTAssertEqual(seen, [])
        }
        await check(watcher, times: 1)
        XCTAssertEqual(seen, [""])
    }

    /// As on a volume that stores times in whole seconds, if a file is edited twice within one.
    func testAnEditThatLooksLikeNoneIsShownAtTheTenthCheck() async throws {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 3
        info.st_ctimespec.tv_nsec = 1 // Only the time of the modification matters.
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
        let emptiedAfter = try XCTUnwrap(OpenFile(path: file.path, didRead: { _ in self.overwrite("") }))
        XCTAssertNil(emptiedAfter.read())
        try write("one")
        let filledAgain = try XCTUnwrap(OpenFile(path: file.path, didRead: { _ in self.overwrite("two") }))
        try write("")
        XCTAssertNil(filledAgain.read())
        try write("")
        let filledAfter = try XCTUnwrap(OpenFile(path: file.path, didRead: { _ in self.overwrite("two") }))
        XCTAssertNil(filledAfter.read())
    }

    /// Otherwise reading would not end while a program writes faster than that.
    func testAGrowingFileIsReadUpToTheSizeItHad() throws {
        var end: UInt64?
        let opened = try XCTUnwrap(OpenFile(path: file.path, didRead: { end = try? $0.offset() }))
        try write("one and more")
        XCTAssertEqual(opened.read(), Data("one".utf8))
        XCTAssertEqual(end, 3, "It should not read more and throw it away")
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

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("one")
        let replaced = try XCTUnwrap(OpenFile(path: file.path, didOpen: {
            try? Data("another file".utf8).write(to: self.file, options: .atomic)
        }))
        XCTAssertEqual(replaced.version.size, 3)
        XCTAssertEqual(replaced.read(), Data("one".utf8))
        XCTAssertEqual(FileVersion(path: file.path)?.size, 12)
    }

    func testAReadFileIsClosed() throws {
        let pipe = folder.appendingPathComponent("pipe").path
        XCTAssertEqual(mkfifo(pipe, 0o600), 0)
        let writer = open(pipe, O_RDWR | O_NONBLOCK) // Without one, a mistake could make opening the pipe wait for ever.
        autoreleasepool {
            XCTAssertNotNil(OpenFile(path: file.path)?.read())
            XCTAssertNil(OpenFile(path: pipe))
        }
        close(writer)
        let stillOpen = (0..<getdtablesize()).filter { descriptor in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(descriptor, F_GETPATH, &path) == 0 && String(cString: path).contains(folder.lastPathComponent)
        }
        XCTAssertEqual(stillOpen, [])
    }

    func testOnlyANewTextStartsTheCountAgain() async throws {
        for isEdited in [false, true] {
            try write("one")
            var info = stat()
            info.st_mode = S_IFREG
            let watcher = FileWatcher()
            var seen: [String] = []
            watcher.steps.look = { _ in FileVersion(file: info) }
            watcher.steps.open = { path in
                var opened = OpenFile(path: path)
                if let version = FileVersion(file: info) { opened?.version = version }
                return opened
            }
            info.st_size = 3
            watcher.start(url: file, interval: 3600) { seen.append($0) }
            for second in [1, 1, 2, 3] {
                info.st_mtimespec.tv_sec = second
                await check(watcher, times: 1)
            }
            if isEdited { try write("two") }
            info.st_mtimespec.tv_sec = 4
            await check(watcher, times: 1) // the third change
            XCTAssertEqual(seen, isEdited ? ["one", "two"] : ["one"])
            try write("three")
            info.st_mtimespec.tv_sec = 5
            await check(watcher, times: 1)
            XCTAssertEqual(seen.last, isEdited ? "two" : "three")
            await check(watcher, times: 1)
            XCTAssertEqual(seen.last, "three")
        }
    }

    func testALinkLeadsToTheFile() throws {
        let link = folder.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertEqual(FileVersion(path: link.path), FileVersion(path: file.path))
        XCTAssertEqual(OpenFile(path: link.path)?.read(), Data("one".utf8))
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

    func testTheViewOnlyTakesANewText() async throws {
        let document = MarkdownDocument(), watcher = FileWatcher()
        document.text = "one"
        var comparisons = 0, updates = 0
        watcher.steps.isSame = { new, shown in
            DispatchQueue.main.async { comparisons += 1 }
            return new.hasSameScalars(as: shown)
        }
        let subscription = document.objectWillChange.sink { updates += 1 }
        defer { subscription.cancel() }
        let page = PageHost(ContentView(document: document, fileURL: file, watcher: watcher))
        try await wait { comparisons >= 1 }
        XCTAssertEqual(updates, 0)
        try write("another")
        try await wait { document.text == "another" }
        XCTAssertEqual(updates, 1)
        page.update(EmptyView())
        try await wait { watcher.watch == nil }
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

private extension NSCondition {
    /// Changes something that others wait for.
    func change<Result>(_ change: () -> Result) -> Result {
        lock()
        defer {
            broadcast()
            unlock()
        }
        return change()
    }
}
