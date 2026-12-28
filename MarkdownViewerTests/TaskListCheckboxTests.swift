import XCTest

/// The viewer never changes the file, so ticking a task must neither be possible nor look possible.
@MainActor
final class TaskListCheckboxTests: XCTestCase {
    func testBoxesShowTheStateOfTheTaskAndAreDisabled() async throws {
        let page = PageHost(markdown: "- [ ] open\n- [x] done\n")
        try await page.wait(until: "document.querySelectorAll('#content li').length === 2")
        let boxes = try await page.evaluate("""
            Array.from(document.querySelectorAll('#content li input[type=checkbox]'), box => [box.checked, box.disabled])
            """) as? [[Bool]]
        XCTAssertEqual(boxes, [[false, true], [true, true]])
    }
}
