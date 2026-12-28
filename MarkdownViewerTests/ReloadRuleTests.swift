import XCTest

/// One letter for what each check finds: a different letter is a different version, "." an empty file, "," the same after
/// it was touched, ":" another empty file, and "-" no file. The result has a "!" for each check that leads to a reload.
final class ReloadRuleTests: XCTestCase {
    func testAChangeCountsOnceTheFileStaysTheSame() {
        XCTAssertEqual(reloads("aabbb"), " ! ! ")
        XCTAssertEqual(reloads("aab-bb"), " !   !", "Without a gap")
        XCTAssertEqual(reloads("aab.bb"), " !   !")
    }

    func testAFileThatKeepsChangingIsReloadedAtEveryThirdCheck() {
        XCTAssertEqual(reloads("abcdefg"), "  !  ! ")
    }

    func testNothingInBetweenDelaysTheThirdChange() {
        XCTAssertEqual(reloads("aabcadea"), " !   !  ", "The shown version")
        XCTAssertEqual(reloads("aababab"), " !    !", "The same two in turn")
        XCTAssertEqual(reloads("aabc.d"), " !   !", "An empty file")
    }

    func testTheCountStartsAgainWhenTheFileStaysAsItIsShown() {
        XCTAssertEqual(reloads("aabcaade"), " !      ")
        XCTAssertEqual(reloads("aabcaadef"), " !      !")
        XCTAssertEqual(reloads(".........bc..d"), "        !     ", "Also if that is empty")
    }

    func testAMissingFileKeepsTheText() {
        XCTAssertEqual(reloads("aa-----bb"), " !      !")
        XCTAssertEqual(reloads("aa-b-c-d-e-f"), " !     !    ", "Also if it comes and goes")
    }

    func testAReloadThatFailedIsTriedAgain() {
        XCTAssertEqual(reloads("aabb-----bbb", failing: 3...3), " ! !     !  ")
        XCTAssertEqual(reloads("aabcdefgh", failing: 4...4), " !  !!  !")
        XCTAssertEqual(reloads("aa..........", failing: 10...10), " !        !!")
        XCTAssertEqual(reloads("aabcdefAghi", failing: 4...6), " !  !!!!!  ", "The last three count")
    }

    func testAnEmptyFileIsNoneOfTheThreeChanges() {
        XCTAssertEqual(reloads("aab.cd"), " !   !")
    }

    func testAnEmptyFileCountsAfterTwoSeconds() {
        XCTAssertEqual(reloads("aa........."), " !        !")
        XCTAssertEqual(reloads("aa..,.,,..."), " !        !", "Touching it does not start the two seconds again")
        XCTAssertEqual(reloads("aa....::::."), " !        !", "Nor does another empty file")
        XCTAssertEqual(reloads("aa.........:"), " !        !!", "The time is over for the next one too")
    }

    func testAnEmptyFileGetsTheFullTimeAgainAfterItWasMissing() {
        XCTAssertEqual(reloads("aa........-........."), " !                 !")
        XCTAssertEqual(reloads("aa....b.........."), " !             ! ", "Or had text")
    }

    func testNewTextAfterAnEmptyFileCountsLikeAnyChange() {
        XCTAssertEqual(reloads("aa....bcc"), " !      !")
    }

    func testAFileWithTimesInWholeSecondsIsReloadedAgainEveryTenChecks() {
        XCTAssertEqual(reloads("aaaaaaaaaaa-aaaaaaaaaaaa", wholeSeconds: true), " !          !         ! ")
        XCTAssertEqual(reloads("aaaa-aaaaaaa", wholeSeconds: true), " !         !", "All checks count")
        XCTAssertEqual(reloads("aaaaaaaaabcadef", wholeSeconds: true), " !         !!  ", "The two changes before it still count")
        XCTAssertEqual(reloads("aaaaaaaaabcadef", wholeSeconds: true, newTextAt: 11), " !         !  !", "But not after a new text")
        XCTAssertEqual(reloads("aaaaaaaaaaaaaaa", failing: 11...12, wholeSeconds: true), " !         !!! ")
        XCTAssertEqual(reloads("aa.........----------...", wholeSeconds: true), " !        !             ", "An empty file hides nothing")
        XCTAssertEqual(reloads("aaaaaaaaaaaaaaaaaaaaaaaa"), " !                      ")
    }

    func testAnotherFileWithTheSameSizeAndTimesIsNew() {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 1
        var file = info, volume = info
        file.st_ino = 1
        volume.st_dev = 1
        XCTAssertNotEqual(FileVersion(file: file), FileVersion(file: info))
        XCTAssertNotEqual(FileVersion(file: volume), FileVersion(file: info))
    }

    func testAShorterFileWithTheSameTimesIsNew() {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 2
        let version = FileVersion(file: info)
        info.st_size = 1
        XCTAssertNotEqual(FileVersion(file: info), version)
    }

    func testEachPartOfBothTimesCounts() {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 1
        info.st_mtimespec = timespec(tv_sec: 1, tv_nsec: 1)
        info.st_ctimespec = timespec(tv_sec: 1, tv_nsec: 1)
        var others = [info, info, info, info]
        others[0].st_mtimespec.tv_sec = 2
        others[1].st_mtimespec.tv_nsec = 2
        others[2].st_ctimespec.tv_sec = 2
        others[3].st_ctimespec.tv_nsec = 2
        for (index, other) in others.enumerated() {
            XCTAssertNotEqual(FileVersion(file: other), FileVersion(file: info), "\(index)")
        }
    }

    func testATouchedFileIsReadOnceAndIsNoneOfTheThreeChanges() {
        XCTAssertEqual(reloads("aaAAAbcd"), " ! !   !")
        XCTAssertEqual(reloads("aaAAbcd"), " ! !  !")
        XCTAssertEqual(reloads("aabcAAdef"), " !  !   !", "Unless the file stays as it was read")
        XCTAssertEqual(reloads("aabcAAd", failing: 4...4), " !  !! ", "Also if it could not be read at first")
        XCTAssertEqual(reloads(".........bc,,,,,,,,:d"), "        !          !!", "Also those before an empty file")
        XCTAssertEqual(reloads("aabcAdeA"), " !  !!  ", "The checks before it still count")
    }

    /// An upper-case letter is the same text after a touch. The checks at the positions in `failing` lead to a reload that cannot read the file.
    private func reloads(_ checks: String, failing: ClosedRange<Int>? = nil, wholeSeconds: Bool = false,
                         newTextAt found: Int? = nil) -> String {
        var rule = ReloadRule()
        var shown: String?
        return String(checks.enumerated().map { position, check -> Character in
            var info = stat()
            info.st_mode = S_IFREG
            info.st_size = ".,:".contains(check) ? 0 : 1
            info.st_ino = check == ":" ? 2 : 1
            info.st_mtimespec = timespec(tv_sec: Int(check.asciiValue!), tv_nsec: wholeSeconds ? 0 : 1)
            info.st_ctimespec.tv_nsec = 1
            let version = check == "-" ? nil : FileVersion(file: info)
            guard rule.shouldReload(version) else { return " " }
            if failing?.contains(position) != true {
                let text = version?.isEmpty == true ? "" : check.lowercased()
                rule.didReload(version, isNew: text != shown || position == found)
                shown = text
            }
            return "!"
        })
    }
}
