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
    }

    func testAnEmptyFileCountsAfterTwoSeconds() {
        XCTAssertEqual(reloads("aa........."), " !        !")
        XCTAssertEqual(reloads("aa..,.,,..."), " !        !", "Touching it does not start the two seconds again")
    }

    func testNewTextAfterAnEmptyFileCountsLikeAnyChange() {
        XCTAssertEqual(reloads("aa....bcc"), " !      !")
    }

    func testTheFileIsReloadedOnceMoreForTimesInWholeSeconds() {
        XCTAssertEqual(reloads("aa" + String(repeating: "a", count: 20)), " !" + String(repeating: " ", count: 9) + "!" + String(repeating: " ", count: 10))
    }

    private func reloads(_ checks: String) -> String {
        var rule = ReloadRule()
        return String(checks.map { check -> Character in
            var info = stat()
            info.st_size = ".,".contains(check) ? 0 : 1
            info.st_mtimespec.tv_sec = Int(check.asciiValue!)
            return rule.shouldReload(check == "-" ? nil : FileVersion(info)) ? "!" : " "
        })
    }
}
