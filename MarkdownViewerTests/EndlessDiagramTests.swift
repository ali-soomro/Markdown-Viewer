import WebKit
import XCTest

/// Two kinds of diagram send Mermaid into an endless loop, which freezes the page for good.
/// They must get the normal inline error instead.
@MainActor
final class EndlessDiagramTests: XCTestCase {
    func testGanttWithoutAnyWorkingDayShowsAnError() async throws {
        try await assertRefused([gantt(excluding: allDays),
                                 gantt(excluding: "Weekends Monday Tuesday Wednesday Thursday Friday"),
                                 gantt(excluding: allDays + "\n  includes 2023-12-30, 2024-01-01, 2024-01-06"),
                                 // Mermaid compares excluded dates in the format of the chart.
                                 gantt(excluding: "09:00", task: "09:00, 3d", format: "HH:mm")],
                                with: "The days this chart excludes", andDrawn: gantt(excluding: "weekends"), showing: ".task")
    }

    func testChartWhoseValuesDoNotFitItsXAxisShowsAnError() async throws {
        try await assertRefused(["x-axis 1 --> 1\n  bar [5, 6]",
                                 "x-axis \"Name\" 2.0 --> 2\n  line [5, 6]",
                                 "bar [5]\n  line [5, 6]",
                                 // The first step still works here, but the second one does not.
                                 "x-axis 1.0000000000000002 --> 1.0000000000000007\n  line [1, 2, 3, 4, 5]",
                                 "x-axis 1 --> \(String(repeating: "9", count: 400))\n  line [5, 6]"].map { "xychart-beta\n  \($0)" },
                                with: "The values of this chart", andDrawn: "xychart-beta\n  bar [5, 6]", showing: ".bar-plot-0 rect + rect")
    }

    func testSimilarDiagramsAreStillDrawn() async throws {
        let manyLongTasks = gantt(excluding: "weekends") + String(repeating: "\n  Task :2024-01-01, 5y", count: 30)
        let diagrams = [(gantt(excluding: "weekends, monday, tuesday, wednesday, thursday"), ".task"),
                        (gantt(excluding: "2024-01-03"), ".task"),
                        (gantt(excluding: allDays, task: "2024-01-01, 2024-01-05"), ".task"),
                        (gantt(excluding: allDays, task: "2024-01-01, 12h"), ".task"),
                        // Each task ends on the last included day, 60 years later.
                        (gantt(excluding: allDays + "\n  includes 2024-01-02, 2024-01-03, 2084-01-01") + "\n  Task :2024-01-01, 3d", ".task"),
                        (manyLongTasks, ".task"),
                        // The most excluded days in a row, 1 January 2134 is the next working day.
                        (gantt(excluding: years(2024...2133), task: "2024-06-25T12:00, 1d", format: "YYYY"), ".task"),
                        ("xychart-beta\n  x-axis 1 --> 1\n  bar [5]", ".bar-plot-0 rect"),
                        ("xychart-beta\n  x-axis 1 --> 2\n  bar [5]\n  line [6, 5]", ".line-plot-1 path"),
                        ("xychart-beta\n  bar [5, 6]\n  line [5]", ".line-plot-1 path"),
                        ("xychart-beta\n  x-axis [a, b]\n  bar [5]\n  line [5, 6]", ".line-plot-1 path"),
                        // Mermaid draws no values on a range that runs backwards, but it does draw the chart.
                        ("xychart-beta\n  x-axis 2 --> 1\n  bar [1, 2, 3, 4]", ".left-axis text")]
        let page = PageHost(markdown: markdown(diagrams.map(\.0)))
        let results = try await waitForDiagrams(showing: diagrams.map(\.1), on: page)
        for (result, (diagram, _)) in zip(results, diagrams) {
            XCTAssertEqual(result, "drawn", diagram)
        }
    }

    /// Mermaid uses the lists again to draw the excluded days, and that must not go on counting.
    func testDaysAreOnlyCountedWhileTasksAreScheduled() async throws {
        // Mermaid would finish this chart in 2141, so the script below cannot freeze the page without the check.
        let refused = gantt(excluding: years(2024...2140), format: "YYYY")
        let page = PageHost(markdown: markdown([refused]))
        let results = try await waitForDiagrams(showing: [".task"], on: page)
        XCTAssertTrue(results[0].hasPrefix("Mermaid error: The days this chart excludes"), results[0])
        try await page.evaluate("""
            mermaid.mermaidAPI.getDiagramFromText(`\(refused)`).then(({ db }) => {
              const lists = [db.getIncludes(), db.getExcludes()];
              let error = '';
              try { db.getTasks(); } catch (e) { error = e.message; }
              window.__result = [error, ...lists.map(list => String(Object.hasOwn(list, 'includes')))];
            });
            0
            """)
        try await page.wait(until: "window.__result", timeout: 60)
        let result = try await page.evaluate("window.__result") as? [String]
        XCTAssertEqual(result, ["The days this chart excludes leave no working day for a task.", "false", "false"])
    }

    private let allDays = "monday, tuesday, wednesday, thursday, friday, saturday, sunday"

    private func years(_ range: ClosedRange<Int>) -> String { range.map(String.init).joined(separator: ", ") }

    private func gantt(excluding days: String, task: String = "2024-01-01, 3d", format: String = "YYYY-MM-DD") -> String {
        "gantt\n  dateFormat \(format)\n  excludes \(days)\n  section One\n  Task :a, \(task)"
    }

    private func markdown(_ diagrams: [String]) -> String {
        diagrams.map { "```mermaid\n\($0)\n```\n" }.joined(separator: "\n")
    }

    /// Checks that each diagram gets an error, and that the ones after it on the same page are drawn.
    private func assertRefused(_ refused: [String], with message: String, andDrawn next: String, showing shape: String,
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        for diagram in refused {
            let page = PageHost(markdown: markdown([diagram, next, "graph TD\n  A --> B"]))
            let results = try await waitForDiagrams(showing: ["*", shape, ".node"], on: page, file: file, line: line)
            XCTAssertTrue(results[0].hasPrefix("Mermaid error: " + message), "\(results[0]) for:\n\(diagram)", file: file, line: line)
            XCTAssertEqual(Array(results.dropFirst()), ["drawn", "drawn"], "After:\n\(diagram)", file: file, line: line)
        }
    }

    /// Waits until all diagrams on the page are drawn or refused. The result is "drawn" for each diagram that has the given
    /// shape, and the text of the others. `PageHost.wait` would wait forever for a frozen page.
    private func waitForDiagrams(showing shapes: [String], on page: PageHost,
                                 file: StaticString = #filePath, line: UInt = #line) async throws -> [String] {
        let script = """
            (() => {
              const shapes = \(shapes), diagrams = [...document.querySelectorAll('#content .mermaid')];
              if (diagrams.length !== shapes.length) return null;
              return diagrams.map((diagram, i) => diagram.querySelector('svg ' + shapes[i]) ? 'drawn' : diagram.textContent);
            })()
            """
        var results: [String]?
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            // SwiftUI may add the web view later.
            try? page.webView.evaluateJavaScript(script) { value, _ in results = results ?? value as? [String] }
            try await Task.sleep(nanoseconds: 50_000_000)
            if let results { return results }
        }
        // A frozen page would keep running and use more and more memory.
        if let process = try? page.webView.value(forKey: "_webProcessIdentifier") as? pid_t, process > 0 { kill(process, SIGKILL) }
        XCTFail("The page is frozen", file: file, line: line)
        throw URLError(.timedOut)
    }
}
