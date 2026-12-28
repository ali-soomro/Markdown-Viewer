import XCTest

/// One letter for what each check finds: a different letter is a different version, "." an empty file, "," the same after
/// it was touched, and "-" no file. The result has a "!" for each check that leads to a reload.
final class ReloadRuleTests: XCTestCase {
    func testAChangeCountsOnceTheFileStaysTheSame() {
        XCTAssertEqual(reloads("aabbb"), " ! ! ")
    }

    func testAFileThatKeepsChangingIsReloadedAtEveryThirdCheck() {
        XCTAssertEqual(reloads("abcdefg"), "  !  ! ")
    }

    func testAMissingFileKeepsTheText() {
        XCTAssertEqual(reloads("aa-----bb"), " !      !")
        XCTAssertEqual(reloads("aa-b-c-d-e-f"), " !     !    ", "Also if it comes and goes")
    }

    func testAReloadThatFailedIsTriedAgain() {
        XCTAssertEqual(reloads("aabb-----bbb", failing: 3...3), " ! !     !  ")
    }

    func testAnEmptyFileCountsAfterTwoSeconds() {
        XCTAssertEqual(reloads("aa........."), " !        !")
        XCTAssertEqual(reloads("aa..,.,,..."), " !        !", "Touching it does not start the two seconds again")
    }

    func testNewTextAfterAnEmptyFileCountsLikeAnyChange() {
        XCTAssertEqual(reloads("aa....bcc"), " !      !")
    }

    func testTheFileIsReloadedOnceMoreForTimesInWholeSeconds() {
        XCTAssertEqual(reloads("aaaaaaaaaaaaaaaaaaaaaa"), " !         !          ")
        XCTAssertEqual(reloads("aaaaaaaaaaa-aaaaaaaaaa"), " !          !         ", "Only checks that find the file count")
    }

    /// The checks at the positions in `failing` lead to a reload that cannot read the file.
    private func reloads(_ checks: String, failing: ClosedRange<Int>? = nil) -> String {
        var rule = ReloadRule()
        return String(checks.enumerated().map { position, check -> Character in
            var info = stat()
            info.st_size = ".,".contains(check) ? 0 : 1
            info.st_mtimespec.tv_sec = Int(check.asciiValue!)
            let version = check == "-" ? nil : FileVersion(info)
            guard rule.shouldReload(version) else { return " " }
            if failing?.contains(position) != true { rule.didReload(version) }
            return "!"
        })
    }
}
