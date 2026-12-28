import XCTest

/// After a reload, the text at the top of the window stays where it was on the screen.
@MainActor
final class ReadingPositionTests: XCTestCase {
    private static func text(_ name: String, _ numbers: ClosedRange<Int>) -> String {
        numbers.map { "\(name) \($0).\n\n" }.joined()
    }

    private static let above = text("Above", 1...60), below = text("Below", 1...60)
    private static let added = text("Added", 1...25)
    private static let same = String(repeating: "Same.\n\n", count: 25)
    private static let diagram = "```mermaid\nflowchart TD\n  A[\"<ul><li>One</li><li>Two</li></ul>\"] --> B --> C --> D --> E --> F\n```\n\n"

    func testTheTextAtTheTopStays() async throws {
        let (above, below, added, same) = (Self.above, Self.below, Self.added, Self.same)
        let read = "Read this.\n\n"
        let repeated = same + read + same + read + same
        let fixed = "## Fixed\n\nA bug.\n\n> ## Quoted\n\n- ## Listed\n\n"
        let cases = [
            ("added above", above + read + below, added + above + read + below),
            ("removed above", added + above + read + below, above + read + below),
            ("added directly above", above + read + below, above + added + read + below),
            ("added directly below", above + read + below, above + read + added + below),
            ("added at the end", above + read + below, above + read + below + added),
            ("removed below", above + read + below + added, above + read + below),
            ("added above and below", above + read + below, added + above + read + below + added),
            ("added above repeated text", repeated, added + repeated),
            ("added below repeated text", repeated, repeated + added),
            ("same text added above", same + read + same, same + same + read + same),
            ("same text added below", same + read + same, same + read + same + same),
            ("same headings added above", repeated + fixed, fixed + repeated + fixed),
        ]
        let page = try await openPage()
        for (name, old, new) in cases {
            let moved = try await reload(page, from: old, to: new, reading: "Read this.", at: -5)
            XCTAssertLessThan(moved, 1.5, name)
        }
    }

    /// They can be much longer than the window, so their items and rows count and not the whole list or table.
    func testItemsAndRowsStay() async throws {
        func lines(_ line: (Int) -> String, _ numbers: ClosedRange<Int>) -> String { numbers.map { line($0) + "\n" }.joined() }
        let kinds: [(String, String, (Int) -> String)] = [
            ("list", "", { "- Item \($0)" }),
            ("numbers", "", { "1. Item \($0)" }),
            ("nested", "- Parent\n", { "  - Item \($0)" }),
            ("nested numbers", "- Parent\n", { "  1. Item \($0)" }),
            ("quote", "> Quote\n>\n", { "> - Item \($0)" }),
            ("table", "| Name |\n| --- |\n", { "| Item \($0) |" }),
        ]
        let page = try await openPage()
        for (name, start, line) in kinds {
            let old = Self.above + start + lines(line, 1...60) + "\nEnd.\n\n" + Self.below
            let longer = Self.above + start + lines(line, 101...110) + lines(line, 1...60) + lines(line, 201...220) + "\nEnd.\n\n" + Self.below
            for number in [30, 55] { // in the middle, and with the end in the window
                let moved = try await reload(page, from: old, to: longer, reading: "Item \(number)", at: 0)
                XCTAssertLessThan(moved, 1.5, "\(name) \(number)")
            }
        }
    }

    /// All items say the same, so only their place in the list tells them apart.
    func testEqualItemsStay() async throws {
        let page = try await openPage()
        func items(_ line: String, _ count: Int) -> String { String(repeating: line + "\n", count: count) }
        let table = Self.above + "| Same |\n| --- |\n" + items("| Same |", 100), bullets = Self.above + items("- Same", 100) + "\n"
        let nested = ["1.", "-"].map { Self.above + "\($0) Parent\n" + items("   \($0) Same", 100) }
        func loose(_ list: String) -> String { // Each item has two paragraphs, and one of them maybe a list in between.
            Self.above + items("- Same\n\n  After\n", 29) + "- Same\n\n" + list + "  After\n\n" + items("- Same\n\n  After\n", 30) + Self.below
        }
        func coded(_ list: String, _ block: String = "  ```\n  Code\n  ```") -> String {
            Self.above + items("- Same\n" + block, 29) + "- Same\n" + list + block + "\n" + items("- Same\n" + block, 30) + "\n" + Self.below
        }
        func lined(_ list: String) -> String { Self.above + items("- Same\n  End", 29) + "- Same\n" + list + "  End\n" + items("- Same\n  End", 30) + "\n" + Self.below }
        func noted(_ note: String) -> String { // Nothing else fits into the window.
            Self.above + items("- Same", 29) + "- ```\(note)\n" + items("  code()", 100) + "  ```\n\n" + Self.text(note, 1...60)
        }
        func footnoted(_ note: String) -> String { // The text after the list is another one, so only the item is the same.
            Self.above + items("- Same", 29) + "- \(note)\n  " + String(repeating: "Long text. ", count: 700) + "\n\n" + Self.text(note.count == 7 ? "One" : "Two", 1...60)
        }
        for (name, old, new, selector, index) in [
            ("added to a nested numbered list", nested[0], nested[0] + items("   1. Added", 25), "li li", 50),
            ("added to a nested bulleted list", nested[1], nested[1] + items("   - Added", 25), "li li", 50),
            ("first inner list", bullets + Self.below, Self.above + items("- Same", 50) + items("  - Added", 25) + items("- Same", 50) + "\n" + Self.below, "li", 49),
            ("notes for a program after the language of code", noted("js title=old"), Self.added + noted("js title=new"), "li", 29),
            ("a footnote that is written in another way", footnoted("[^1]: A"), Self.added + footnoted("[^1]\\: A"), "li", 29),
            ("a blank line that HTML leaves out", noted("mermaid"), Self.added + noted("mermaid\n"), "li", 29),
            ("another unknown language of code", noted("one"), Self.added + noted("two"), "li", 29),
            ("list between two lines", lined(""), lined("  - # Added\n"), "li", 29),
            ("list before code", coded(""), coded("  - Added\n"), "li", 29),
            ("list before a quote", coded("", "  > Quote"), coded("  - Added\n", "  > Quote"), "li", 29),
            ("text after the inner list", loose(""), loose("  - Added\n\n"), "li", 29),
            ("added above a table", table, Self.added + table, "tr", 50),
            ("added to a table", table, table + items("| Added |", 25), "tr", 50),
            ("the same kind of list after it", bullets + Self.below, bullets + items("* Same", 25) + "\n" + Self.below, "li", 50),
            ("another kind of list after it", bullets + Self.below, bullets + items("1. Same", 25) + "\n" + Self.below, "li", 90),
        ] {
            let places = try await page.evaluate("""
                var item = () => document.querySelectorAll('#content \(selector)')[\(index)].getBoundingClientRect().top;
                render(\(quoted(old)));
                scrollTo(0, scrollY + item());
                var before = item();
                render(\(quoted(new)));
                [before, item()]
                """) as? [Double] ?? []
            try await waitForFrames(page)
            let last = try await page.evaluate("item()") as? Double
            for place in [places.first, places.last, last] { XCTAssertEqual(place ?? 99, 0, accuracy: 1.5, name) }
        }
    }

    /// The first block in the window is edited or removed, so the next one stays.
    func testTheNextTextStaysIfTheFirstIsGone() async throws {
        let page = try await openPage()
        for (name, old, new) in [
            ("edited", "```\nOne\nTwo\n```\n\n", "```\nOne\nTwo\nThree\nFour\n```\n\n"),
            ("list in a quote", "- Item\n\n  > Quote\n\n", "- Item\n\n  > Quote\n  > - Added\n\n"),
            ("removed", "```\nOne\nTwo\n```\n\n", ""),
            ("line break", "One\nTwo\n\n", "One  \nTwo\n\n"),
            ("heading level", "###### Title\n\n", "# Title\n\n"),
            ("a space at the end", "- Item&#x202f;\n\n", "- Item\n\nNew.\n\n"),
            ("not the first item any more", "- Item\n\n", "- Added\n- Item\n- More\n\n"),
            ("text like the mark of the first item", "- Item\n\n", "- Added\n- first Item\n- true,Item\n- More\n\n"),
            ("line breaks in code", "- ```\n  One\n\n  Two\n  ```\n\n", "- ```\n  One\n\n\n\n  Two\n  ```\n\n"),
            ("line breaks at the start of code", "- ```\n  One\n  ```\n\n", "- ```\n\n\n  One\n  ```\n\n"),
            ("line breaks at the start of a diagram", "- ```mermaid\n  One\n  ```\n\n", "- ```mermaid\n\n\n  One\n  ```\n\n"),
            ("copied", "Once.\n\n", "New.\n\nOnce.\n\nNew.\n\nOnce.\n\nNew.\n\n"),
        ] {
            let moved = try await reload(page, from: Self.above + old + "Read this.\n\n" + Self.below,
                                         to: Self.above + new + "Read this.\n\n" + Self.below, reading: "Read this.", at: 40)
            XCTAssertLessThan(moved, 1.5, name)
        }
    }

    func testManyLineBreaksInAnItemAreNoProblem() async throws {
        let page = try await openPage()
        let breaks = String(repeating: "\n", count: 200_000), entities = String(repeating: "&#10;", count: 200_000)
        for item in ["- ```\n  One\(breaks)  Two\n  ```\n", "- One\(entities)Two\n"] {
            let time = try await page.evaluate("var start = performance.now(); render(\(quoted(item))); performance.now() - start") as? Double
            XCTAssertLessThan(time ?? .infinity, 20_000) // It took more than a minute when each line break looked at all others.
        }
    }

    /// A text like the id of a heading is still a part of the text. If it was left out, the reader would follow it.
    func testATextThatLooksLikeAnIdCounts() async throws {
        let page = try await openPage()
        let read = "Read this.\n\n"
        let moved = try await reload(page, from: Self.above + "`<h2 id=\"a\">`\n\n" + read + Self.below,
                                     to: Self.added + Self.above + read + Self.below + "`<h2 id=\"b\">`\n\n" + Self.added, reading: "Read this.", at: 40)
        XCTAssertLessThan(moved, 1.5)
    }

    /// The next text occurs only once, but this one comes first.
    func testACopyAtTheTopStaysToo() async throws {
        let page = try await openPage()
        let start = "Same.\n\n" + Self.above + "Same.\n\n", end = "Read this.\n\n" + Self.below
        let moved = try await reload(page, from: start + end, to: start + Self.added + end + Self.added, reading: "Same.", at: 5)
        XCTAssertLessThan(moved, 1.5)
    }

    /// The reader should not follow the item to its new place, because it was edited too.
    func testALineBreakThatIsWrittenAsAnEntityCounts() async throws {
        let page = try await openPage()
        let read = "Read this.\n\n"
        for (old, new) in [("- Item&#10;\n\n", "- Item\n\n"), ("- One\n  Two\n\n", "- One&#10;Two\n\n")] {
            let moved = try await reload(page, from: Self.above + old + read + Self.below,
                                         to: Self.added + Self.above + read + Self.below + new + Self.added, reading: "Read this.", at: 40)
            XCTAssertLessThan(moved, 1.5, old)
        }
    }

    func testALabelMayHaveTheClassOfThePlaceForDrawing() async throws {
        let page = try await openPage()
        try await openDrawn(page, "```mermaid\nflowchart TD\n  A[\"<div class='diagram-drawing'>Label</div>\"]\n```\n", count: 1)
        let height = try await page.evaluate("document.querySelector('#content .mermaid .diagram-drawing').getBoundingClientRect().height") as? Double
        XCTAssertGreaterThan(height ?? 0, 10)
    }

    /// Otherwise the text would not fit into its box.
    func testMermaidMeasuresTextInTheFontOfThePage() async throws {
        let page = try await openPage()
        let config = "---\nconfig:\n  fontFamily: monospace\n  themeCSS: \"&, & .label { font-family: inherit !important }\"\n---\n"
        try await openDrawn(page, "```mermaid\n" + config + "flowchart TD\n  A[WWWWWWWWWWWWWWWW]\n```\n", count: 1)
        let difference = try await page.evaluate("""
            (label => label.scrollWidth - label.closest('foreignObject').width.baseVal.value)(document.querySelector('#content .mermaid foreignObject div'))
            """) as? Double
        XCTAssertLessThan(difference ?? 99, 1.5)
    }

    /// Nothing else is visible, so only what follows can tell the copies apart.
    func testTheRightCopyOfALongTextStays() async throws {
        let page = try await openPage()
        let long = "```\n" + String(repeating: "Same\n", count: 100) + "```\n\n"
        let places = try await page.evaluate("""
            var copy = () => Array.from(document.querySelectorAll('#content pre')).pop().getBoundingClientRect();
            render(\(quoted(long + Self.above + long + Self.below)));
            scrollTo(0, scrollY + copy().top + 100);
            var before = copy();
            render(\(quoted(long + Self.above + long + "New.\n\n" + long + Self.below)));
            [before.top, copy().top, before.bottom - innerHeight]
            """) as? [Double] ?? []
        XCTAssertEqual(places.first ?? 0, -100, accuracy: 1.5)
        XCTAssertEqual(places.dropFirst().first ?? 0, -100, accuracy: 1.5)
        XCTAssertGreaterThan(places.last ?? 0, 0, "It should fill the window")
    }

    /// The first block in the window occurs several times, and the next one shows which copy it is.
    func testTheRightCopyStays() async throws {
        let page = try await openPage()
        let old = "Same.\n\n" + Self.above + "Same.\n\nRead this.\n\n" + Self.below
        for (name, new) in [
            ("between two changes", Self.added + "Same.\n\n" + Self.above + "Same.\n\nNew.\n\nRead this.\n\n" + Self.below + Self.added),
            ("copy removed between two changes", Self.added + "Same.\n\n" + Self.above + "Read this.\n\n" + Self.below + Self.added),
        ] {
            let moved = try await reload(page, from: old, to: new, reading: "Read this.", at: 30)
            XCTAssertLessThan(moved, 1.5, name)
        }
    }

    func testTheShareOfThePageStaysIfAllVisibleTextIsGone() async throws {
        let page = try await openPage()
        let kept = try await page.evaluate("""
            render(\(quoted(Self.above + Self.below)));
            scrollTo(0, bottom() / 2);
            render(\(quoted(Self.text("Other", 1...240))));
            var kept = Math.abs(scrollY - bottom() / 2) < 3;
            scrollTo(0, 100);
            kept
            """)
        XCTAssertEqual(kept as? Bool, true)
        try await waitForFrames(page)
        let position = try await page.evaluate("scrollY")
        XCTAssertEqual(position as? Int, 100, "Scrolling right after the reload should not be undone")
    }

    /// Someone who writes at the end wants to see the new text.
    func testTheEndOfThePageStaysTheEnd() async throws {
        let page = try await openPage()
        // Within a point of the end counts as the end.
        for (new, distance) in [(Self.above + Self.added, 0), (Self.above + Self.added, 1), (Self.added + Self.above, 0), (Self.text("Above", 1...40), 0)] {
            let state = try await page.evaluate("""
                render(\(quoted(Self.above)));
                scrollTo(0, bottom() - \(distance));
                var before = scrollY;
                render(\(quoted(new)));
                [before, bottom() - scrollY]
                """) as? [Int] ?? []
            XCTAssertGreaterThan(state.first ?? 0, 0)
            XCTAssertEqual(state.last, 0)
            try await waitForFrames(page)
            let distance = try await page.evaluate("bottom() - scrollY") as? Int
            XCTAssertEqual(distance, 0)
        }
    }

    func testTheTopOfThePageStays() async throws {
        let page = try await openPage()
        for old in [Self.above, "Short.\n\n"] {
            let state = try await page.evaluate("""
                render(\(quoted(old)));
                scrollTo(0, 0);
                render(\(quoted(Self.added + Self.above)));
                var atOnce = scrollY;
                scrollTo(0, 1);
                var before = place('Added 1.');
                render(\(quoted("New.\n\n" + Self.added + Self.above)));
                var moved = place('Added 1.') - before;
                scrollTo(0, 100);
                [atOnce, moved, scrollY]
                """) as? [Double]
            XCTAssertEqual(state, [0, 0, 100])
            try await waitForFrames(page)
            let position = try await page.evaluate("scrollY")
            XCTAssertEqual(position as? Int, 100, "Scrolling right after the reload should not be undone")
        }
    }

    /// The first save removes so much that the page is at its top. The second one comes while a diagram is drawn.
    func testTheTopStaysTheTopAtTheNextSave() async throws {
        let page = try await openPage()
        let end = "Read this.\n\n" + Self.below + Self.diagram
        try await openDrawn(page, Self.above + end, count: 1)
        let position = try await page.evaluate("""
            scrollTo(0, scrollY + place('Read this.') - 300);
            render(\(quoted("Above 60.\n\n" + end)));
            var first = scrollY;
            render(\(quoted(Self.added + "Above 60.\n\n" + end)));
            [first, scrollY]
            """) as? [Int]
        XCTAssertEqual(position, [0, 0])
        try await waitUntilDrawn(page, count: 1)
        let last = try await page.evaluate("scrollY")
        XCTAssertEqual(last as? Int, 0)
    }

    /// Diagrams are drawn again after each reload, and until then their short source is shown.
    func testDiagramsDoNotMoveTheText() async throws {
        let page = try await openPage()
        let read = "Read this.\n\n"
        let old = Self.diagram + Self.above + Self.diagram + Self.diagram + read + Self.below
        try await openDrawn(page, old, count: 3)
        let labels = try await page.evaluate("document.querySelectorAll('#content .mermaid li').length") as? Int
        XCTAssertEqual(labels, 6, "Items in diagrams are not blocks of the document")
        try await page.evaluate("""
            document.body.style.minWidth = '3000px';
            scrollTo(50, scrollY + place('Read this.') - 5);
            var end = Array.from(document.querySelectorAll('#content .mermaid')).pop().getBoundingClientRect().bottom;
            render(\(quoted(Self.added + old)));
            scrollTo(60, scrollY);
            """)
        try await waitUntilDrawn(page, count: 3)
        let state = try await page.evaluate("[place('Read this.'), scrollX, end]") as? [Double] ?? []
        XCTAssertEqual(state.first ?? 0, 5, accuracy: 1.5)
        XCTAssertEqual(state.dropFirst().first, 60, "The sideways position should stay too")
        XCTAssertLessThan(state.last ?? 0, 1, "All diagrams should be above the window")
    }

    /// The page never moves in between, and not only when the last diagram is there.
    func testEachDiagramLeavesTheTextInPlace() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + Self.diagram + "Read this.\n\n" + Self.below
        try await openDrawn(page, old, count: 2)
        try await holdDiagrams(page)
        try await page.evaluate("scrollTo(0, scrollY + place('Read this.') - 5); render(\(quoted(Self.added + old)))")
        for count in 1...2 {
            try await page.wait(until: "held.length === \(count)", timeout: 60)
            try await page.evaluate("held[\(count - 1)]()")
            try await waitUntilDrawn(page, count: count)
            let top = try await page.evaluate("place('Read this.')") as? Double
            XCTAssertEqual(top ?? 0, 5, accuracy: 1.5, "\(count)")
        }
    }

    /// Mermaid finishes a diagram for the version before the last one.
    func testADiagramOfAnOlderVersionMovesNothing() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + "Read this.\n\n" + Self.below
        try await openDrawn(page, old, count: 1)
        try await holdDiagrams(page)
        try await page.evaluate("scrollTo(0, scrollY + place('Read this.') - 5); render(\(quoted(Self.added + old)))")
        try await page.wait(until: "held.length === 1", timeout: 60)
        // Something above gets higher, which only the newer diagram may correct.
        try await page.evaluate("render(\(quoted("More.\n\n" + Self.added + old))); document.body.style.paddingTop = '132px'; var y = scrollY; held[0]()")
        try await page.wait(until: "held.length === 2", timeout: 60)
        try await waitForFrames(page)
        let state = try await page.evaluate("[document.querySelectorAll('#content .mermaid svg').length, scrollY - y]") as? [Double]
        XCTAssertEqual(state, [0, 0])
        try await page.evaluate("held[1]()")
        try await waitUntilDrawn(page, count: 1)
        let top = try await page.evaluate("place('Read this.')") as? Double
        XCTAssertEqual(top ?? 0, 5, accuracy: 1.5)
    }

    /// The second version is outdated before Mermaid has time for it. Its diagram could wait long for a picture. The heading has
    /// the name of the place where Mermaid draws, which it looks for in the whole page.
    func testOnlyTheNewestVersionIsDrawnNext() async throws {
        let page = try await openPage()
        try await holdDiagrams(page)
        try await page.evaluate("""
            performance.now = () => 1234;
            var asked = [];
            const hold = mermaid.render;
            mermaid.render = (id, text, ...rest) => { asked.push([id, text.trim()]); return hold(id, text, ...rest); };
            render('```mermaid\\nflowchart TD; A\\n```');
            """)
        try await page.wait(until: "held.length === 1", timeout: 60)
        let id = try await page.evaluate("asked[0][0]") as? String ?? ""
        try await page.evaluate("render('```mermaid\\nflowchart TD; B\\n```')")
        try await waitForFrames(page)
        try await page.evaluate("render(\(quoted("# d\(id)\n\n```mermaid\nflowchart TD; C\n```"))); held[0]()")
        try await page.wait(until: "held.length === 2", timeout: 60)
        try await page.evaluate("held[1]()")
        try await waitUntilDrawn(page, count: 1)
        let asked = try await page.evaluate("asked.map(([, text]) => text.at(-1))") as? [String]
        XCTAssertEqual(asked, ["A", "C"])
        let headings = try await page.evaluate("document.querySelectorAll('#content h1').length") as? Int
        XCTAssertEqual(headings, 1)
        let isSafe = try await page.evaluate("document.querySelector('#content h1').id !== 'd' + asked[0][0]") as? Bool
        XCTAssertEqual(isSafe, true)
    }

    /// Scroll bars that are always shown take space from the window.
    func testAScrollBarIsNotAPartOfTheWindow() async throws {
        let page = try await openPage()
        let old = Self.above + "Read this.\n\n" + Self.below
        let state = try await page.evaluate("""
            document.head.insertAdjacentHTML('beforeend', '<style>::-webkit-scrollbar { width: 20px; height: 20px }</style>');
            document.body.style.minWidth = '3000px';
            render(\(quoted(old)));
            var end = () => document.documentElement.scrollHeight - document.documentElement.clientHeight;
            scrollTo(0, end() - 2);
            var before = place('Below 60.');
            render(\(quoted(old + Self.added)));
            var after = place('Below 60.');
            scrollTo(0, end());
            render(\(quoted(old)));
            [innerHeight - document.documentElement.clientHeight, after - before, end() - scrollY]
            """) as? [Double] ?? []
        XCTAssertEqual(state.first, 20, "There should be a scroll bar")
        XCTAssertEqual(state.dropFirst().first ?? 99, 0, accuracy: 1.5)
        XCTAssertEqual(state.last, 0, "The very end should stay the very end")

        // The only text that stays is at an edge of the window.
        for (top, isKept) in [("1.25 - height", true), ("0.75 - height", false), ("clientHeight - 1.25", true), ("clientHeight - 0.75", false)] {
            let places = try await page.evaluate("""
                var content = document.getElementById('content');
                content.style.transform = '';
                render(\(quoted(Self.above + "Keep.\n\n" + Self.below)));
                var { clientHeight } = document.documentElement, { height } = content.querySelector('p').getBoundingClientRect();
                scrollTo(0, scrollY + place('Keep.') - (\(top)));
                content.style.transform = `translateY(${\(top) - place('Keep.')}px)`;
                var share = scrollY / end(), before = place('Keep.');
                render(\(quoted(Self.text("Other", 1...150) + "Keep.\n\n" + Self.text("Different", 1...20))));
                [before - (\(top)), place('Keep.') - before, scrollY - share * end()]
                """) as? [Double] ?? []
            XCTAssertEqual(places.first ?? 99, 0, accuracy: 0.1, top)
            XCTAssertEqual(places.dropFirst().first.map { abs($0) < 1 }, isKept, top)
            XCTAssertEqual(places.last.map { abs($0) < 1 }, !isKept, top)
        }
    }

    /// WebKit can scroll by itself to keep another text in place, which is not the reader's doing.
    func testAWindowThatGetsNarrowerKeepsTheDiagram() async throws {
        let page = try await openPage()
        let long = (1...60).map { "Above \($0). " + String(repeating: "More words. ", count: 12) + "\n\n" }.joined()
        let old = long + Self.diagram + Self.below
        try await openDrawn(page, old, count: 1)
        try await holdDiagrams(page, withoutHelp: false)
        let before = try await page.evaluate("""
            var diagram = () => document.querySelector('#content .mermaid').getBoundingClientRect();
            scrollTo(0, scrollY + diagram().bottom - 100);
            var before = diagram().top;
            render(\(quoted(old + Self.added)));
            before
            """) as? Double ?? 0
        try await page.wait(until: "held.length === 1", timeout: 60)
        let position = try await page.evaluate("scrollY") as? Int
        try page.webView.window?.setContentSize(NSSize(width: 500, height: 700))
        try await page.wait(until: "innerWidth === 500")
        try await waitForFrames(page)
        let positionNow = try await page.evaluate("scrollY") as? Int
        XCTAssertEqual(positionNow, position)
        let isOff = "!CSS.supports('overflow-anchor', 'none') || getComputedStyle(document.documentElement).overflowAnchor === 'none'"
        let isOffMeanwhile = try await page.evaluate(isOff) as? Bool
        XCTAssertEqual(isOffMeanwhile, true)
        try await page.evaluate("held[0]()")
        try await waitUntilDrawn(page, count: 1)
        let isOnAgain = try await page.evaluate("document.documentElement.style.overflowAnchor === ''") as? Bool
        XCTAssertEqual(isOnAgain, true)
        let after = try await page.evaluate("diagram().top") as? Double
        XCTAssertEqual(after ?? 0, before, accuracy: 1.5)
    }

    /// WebKit scrolls then, and the text that the reader saw is somewhere else in the window.
    func testAWindowThatGetsTooHighForTheScrollPositionMovesNothingLater() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + "Read this.\n\n" + Self.text("Next", 1...20)
        try await openDrawn(page, old, count: 1)
        try await holdDiagrams(page)
        try await page.evaluate("scrollTo(0, scrollY + place('Read this.') - 5); render(\(quoted("New.\n\n" + old)))")
        try await page.wait(until: "held.length === 1", timeout: 60)
        let position = try await page.evaluate("var y = scrollY; y") as? Int ?? 0
        try page.webView.window?.setContentSize(NSSize(width: 900, height: 1100))
        try await page.wait(until: "innerHeight === 1100")
        try await waitForFrames(page)
        let clamped = try await page.evaluate("scrollY") as? Int ?? 0
        XCTAssertLessThan(clamped, position)
        try await page.evaluate("held[0]()")
        try await waitUntilDrawn(page, count: 1)
        let last = try await page.evaluate("scrollY") as? Int
        XCTAssertEqual(last, clamped)
    }

    /// Its source is so short that it is above the window until the diagram is drawn.
    func testADiagramAtTheTopStays() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + Self.below
        for reloads in 1...2 {
            try await openDrawn(page, old, count: 1)
            let before = try await page.evaluate("""
                var diagram = () => document.querySelector('#content .mermaid').getBoundingClientRect();
                scrollTo(0, scrollY + diagram().bottom - 100);
                var before = diagram().top;
                for (let i = 0; i < \(reloads); i++) render('Added ' + i + '\\n\\n' + \(quoted(Self.added + old)));
                before
                """) as? Double ?? 0
            XCTAssertLessThan(before, -200, "The source should be shorter than the hidden part of the diagram")
            try await waitUntilDrawn(page, count: 1)
            let after = try await page.evaluate("diagram().top") as? Double
            XCTAssertEqual(after ?? 0, before, accuracy: 1.5, "\(reloads) reloads")
        }
    }

    /// The label of this diagram contains a list, but that is not where the item ends.
    func testADiagramInAnItemStays() async throws {
        let page = try await openPage()
        let item = Self.above + "- Item\n\n  " + Self.diagram.replacingOccurrences(of: "\n", with: "\n  ") + "\n\n"
        try await openDrawn(page, item + Self.below, count: 1)
        let before = try await page.evaluate("""
            var diagram = () => document.querySelector('#content .mermaid').getBoundingClientRect();
            scrollTo(0, scrollY + diagram().bottom - 100);
            var before = diagram().top;
            render(\(quoted(Self.added + item + Self.text("Other", 1...60))));
            before
            """) as? Double ?? 0
        try await waitUntilDrawn(page, count: 1)
        let after = try await page.evaluate("diagram().top") as? Double
        XCTAssertEqual(after ?? 0, before, accuracy: 1.5)
    }

    /// The source of a diagram is shorter, so the height of the page changes once more when it is drawn.
    func testTheEndAndTheShareCountDrawnDiagrams() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + Self.below
        try await openDrawn(page, old, count: 1)
        try await holdDiagrams(page)
        try await page.evaluate("document.body.style.minWidth = '3000px'; 0")
        for (index, (share, new)) in [(1.0, old + Self.added), (0.8, Self.above + Self.diagram + Self.text("Other", 1...60))].enumerated() {
            let start = try await page.evaluate("scrollTo(50, bottom() * \(share)); var start = scrollY - bottom() * \(share); render(\(quoted(new))); start") as? Double
            XCTAssertEqual(start ?? 99, 0, accuracy: 1, "\(share)")
            try await page.wait(until: "held.length === \(index + 1)", timeout: 60)
            try await page.evaluate("held[\(index)]()")
            try await waitUntilDrawn(page, count: 1)
            let state = try await page.evaluate("[scrollY - bottom() * \(share), scrollX]") as? [Double] ?? []
            XCTAssertEqual(state.first ?? 99, 0, accuracy: 1, "\(share)")
            XCTAssertEqual(state.last, 50, "The sideways position should stay too")
        }
    }

    /// Without the diagram the page is too short for the place, so after the first save the window shows its end or all of it.
    func testTheTextNearADiagramStaysAtTheNextSave() async throws {
        let page = try await openPage()
        for (old, top) in [(Self.above + "Read this.\n\n" + Self.diagram, 10), (Self.diagram + "Read this.\n\n" + Self.text("Next", 1...8), 330)] {
            try await openDrawn(page, old, count: 1)
            let isAtEnd = try await page.evaluate("""
                scrollTo(0, scrollY + place('Read this.') - \(top));
                var before = place('Read this.');
                render(\(quoted("One.\n\n" + old)));
                var isAtEnd = scrollY === bottom();
                render(\(quoted("One.\n\nTwo.\n\n" + old)));
                isAtEnd
                """) as? Bool
            XCTAssertEqual(isAtEnd, true)
            try await waitUntilDrawn(page, count: 1)
            let places = try await page.evaluate("[before, place('Read this.')]") as? [Double] ?? []
            XCTAssertEqual(places.first ?? 99, Double(top), accuracy: 1.5)
            XCTAssertEqual(places.last ?? 99, Double(top), accuracy: 1.5)
        }
    }

    /// The page is so short without the diagram that the window shows all of it.
    func testADiagramInAShortDocumentStays() async throws {
        let page = try await openPage()
        let old = Self.diagram + "[Top](#) [Missing](#missing)\n\n"
        for (name, script, expected) in [("reload", "", 50), ("two reloads", "render(__lastMarkdown + 'More.');", 50),
                                         ("jump", "document.querySelector('#content a').click();", 0),
                                         ("another diagram", "render(__lastMarkdown.replace('--> F', '--> G'));", 0),
                                         ("no jump", "document.querySelector('#content a + a').click();", 50)] {
            try await openDrawn(page, old, count: 1)
            let state = try await page.evaluate("""
                scrollTo(0, 50);
                var before = scrollY;
                render(\(quoted(old + "Added.\n\n")));
                \(script)
                [before, scrollY]
                """)
            XCTAssertEqual(state as? [Int], [50, 0], name)
            try await waitUntilDrawn(page, count: 1)
            let position = try await page.evaluate("scrollY")
            XCTAssertEqual(position as? Int, expected, name)
        }
    }

    /// The second save adds text between two visible paragraphs while a diagram further down is drawn.
    func testTheFirstTextStaysWhileADiagramIsDrawn() async throws {
        let page = try await openPage()
        func document(_ first: String) -> String { Self.above + first + "Next.\n\n" + Self.below + Self.diagram }
        try await openDrawn(page, document("Old.\n\n"), count: 1)
        try await page.evaluate("""
            scrollTo(0, scrollY + place('Old.') - 5);
            render(\(quoted(document("Read this.\n\n"))));
            render(\(quoted(document("Read this.\n\n" + Self.added))));
            """)
        try await waitUntilDrawn(page, count: 1)
        let top = try await page.evaluate("place('Read this.')") as? Double
        XCTAssertEqual(top ?? 0, 5, accuracy: 1.5)
    }

    /// The layout changes without scrolling, as in a window of another width.
    func testEachReloadStartsFromWhatIsVisible() async throws {
        let page = try await openPage()
        let old = Self.above + "Read this.\n\n" + Self.below
        let moved = try await reload(page, from: old, to: old + Self.added, reading: "Read this.", at: -5)
        XCTAssertLessThan(moved, 1.5)
        try await page.evaluate("""
            document.documentElement.style.overflowAnchor = 'none';
            document.body.style.paddingTop = '432px';
            var before = place('Read this.');
            render(\(quoted(Self.added + Self.text("Above", 1...30) + Self.same + Self.text("Above", 31...60) + "Read this.\n\n" + Self.below + Self.added)));
            """)
        let places = try await page.evaluate("[before, place('Read this.')]") as? [Double] ?? []
        XCTAssertEqual(places.first ?? 0, 395, accuracy: 1.5)
        XCTAssertEqual(places.last ?? 0, 395, accuracy: 1.5)
    }

    func testDiagramsDoNotUndoScrolling() async throws {
        let page = try await openPage()
        let old = Self.above + "Read this.\n\n" + Self.below + Self.diagram
        for script in ["", "render(__lastMarkdown + 'More.');"] {
            try await openDrawn(page, old, count: 1)
            try await page.evaluate("""
                scrollTo(0, scrollY + place('Read this.') + 5);
                render(\(quoted(Self.added + old)));
                scrollTo(0, scrollY + place('Read this.') + 300);
                \(script)
                """)
            try await waitUntilDrawn(page, count: 1)
            let top = try await page.evaluate("place('Read this.')") as? Double
            XCTAssertEqual(top ?? 0, -300, accuracy: 1.5, script)
        }
    }

    /// Mermaid draws outside the document and waits there for pictures in the diagram. The width counts for some diagrams.
    /// The links in it cannot be seen, so the tab key should not lead to them.
    func testThePageDoesNotGetLongerWhileMermaidDraws() async throws {
        let page = try await openPage()
        let diagram = Self.diagram.replacingOccurrences(of: "B -->", with: "B[\"<img alt='Picture'>\"] -->")
        let positioned = diagram.replacingOccurrences(of: "flowchart", with: "---\nconfig:\n  themeCSS: \"& { position: absolute; top: 10000px; height: 300px }\"\n---\nflowchart")
        for (width, markdown) in [(900, Self.above + diagram), (700, Self.above + diagram), (1400, Self.above + diagram), (900, Self.above + positioned)] {
            try page.webView.window?.setContentSize(NSSize(width: width, height: 700))
            try await page.wait(until: "innerWidth === \(width)", timeout: 60)
            try await waitForFrames(page)
            let seen = try await page.webView.callAsyncJavaScript("""
                Object.defineProperty(HTMLImageElement.prototype, 'complete', { get: () => false, configurable: true });
                const { mermaid } = window;
                window.mermaid = undefined;
                render(text);
                const content = document.getElementById('content'), height = document.documentElement.scrollHeight, seen = [];
                window.mermaid = mermaid;
                render(text);
                const end = performance.now() + 60000;
                while (!document.querySelector('#content .mermaid') && performance.now() < end) {
                  const drawing = document.querySelector('body > .diagram-drawing');
                  for (const picture of drawing?.querySelectorAll('img') ?? []) {
                    seen.push(document.documentElement.scrollHeight - height, drawing.clientWidth - content.clientWidth,
                              drawing.inert && getComputedStyle(drawing).contain === 'paint' ? 0 : 1); // Nothing shows outside.
                    picture.dispatchEvent(new Event('load')); // Without an address it would never come.
                  }
                  await new Promise(go => setTimeout(go));
                }
                return [innerWidth, ...seen];
                """, arguments: ["text": markdown], contentWorld: .page) as? [Double] ?? []
            XCTAssertEqual(seen.first, Double(width))
            XCTAssertGreaterThan(seen.count, 1, "Mermaid should wait for the picture")
            XCTAssertEqual(seen.dropFirst().filter { $0 != 0 }, [], "\(width)")
            try await waitUntilDrawn(page, count: 1)
        }
    }

    func testAPictureThatOnlyLoadsWhenItIsVisibleDoesNotHoldUpADiagram() async throws {
        let page = try await openPage()
        let picture = "data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 width=%2732%27 height=%2732%27/%3E"
        for breaks in [1, 300] {
            let label = "Text" + String(repeating: "<br>", count: breaks) + "<img loading='lazy' src='\(picture)' width='32' height='32'>"
            try await openDrawn(page, Self.above + Self.diagram.replacingOccurrences(of: "B -->", with: "B[\"\(label)\"] -->"), count: 1)
            let width = try await page.evaluate("document.querySelector('#content .mermaid img').naturalWidth") as? Int
            XCTAssertEqual(width, 32)
            let loading = try await page.evaluate("document.querySelector('#content .mermaid img').getAttribute('loading')") as? String
            XCTAssertEqual(loading, "eager")
            let rest = try await page.evaluate("document.querySelectorAll('body > :not(#content)').length") as? Int
            XCTAssertEqual(rest, 0)
            try await page.evaluate("render('')")
        }
    }

    /// The first save removes so much that the page is at its top, although it is only one point higher than the window.
    func testTheTopOfAPageThatBarelyScrollsStaysTheTop() async throws {
        let page = try await openPage()
        let end = "Read this.\n\n" + Self.diagram
        try await openDrawn(page, Self.above + end + Self.below, count: 1)
        let state = try await page.evaluate("""
            scrollTo(0, scrollY + place('Read this.') - 300);
            render(\(quoted(end)));
            document.documentElement.style.height = document.documentElement.clientHeight + 1 + 'px';
            var before = [scrollY, bottom()];
            render(\(quoted(Self.added + end)));
            [...before, scrollY]
            """) as? [Int]
        XCTAssertEqual(state, [0, 1, 0])
    }

    func testTheTextStaysWithoutMermaidToo() async throws {
        let page = try await openPage()
        let old = Self.above + "Read this.\n\n" + Self.below
        let state = try await page.evaluate("""
            mermaid = undefined;
            render(\(quoted(old)));
            scrollTo(0, scrollY + place('Read this.') - 5);
            render(\(quoted(Self.added + old)));
            [place('Read this.'), document.documentElement.style.overflowAnchor === '' ? 1 : 0]
            """) as? [Double] ?? []
        XCTAssertEqual(state.first ?? 99, 5, accuracy: 1.5)
        XCTAssertEqual(state.last, 1, "WebKit may help again")
    }

    /// The first diagram leaves the text in place. While the second one is drawn the reader is elsewhere, and later the same
    /// position shows other text.
    func testOnceTheReaderIsElsewhereNothingIsPutBack() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + Self.diagram + Self.diagram + "Read this.\n\n" + Self.below
        try await openDrawn(page, old, count: 3)
        try await holdDiagrams(page)
        try await page.evaluate("scrollTo(0, scrollY + place('Read this.') - 5); render(\(quoted(old + Self.added)))")
        func finishDiagram(_ number: Int) async throws {
            try await page.wait(until: "held.length === \(number)", timeout: 60)
            try await page.evaluate("held[\(number - 1)]()")
            try await waitUntilDrawn(page, count: number)
        }
        try await finishDiagram(1)
        let top = try await page.evaluate("var y = scrollY; place('Read this.')") as? Double
        XCTAssertEqual(top ?? 99, 5, accuracy: 1.5)
        try await page.evaluate("scrollTo(0, y - 400)")
        try await waitForFrames(page)
        try await finishDiagram(2)
        try await page.evaluate("scrollTo(0, y)")
        try await waitForFrames(page)
        try await finishDiagram(3)
        let moved = try await page.evaluate("scrollY - y") as? Int
        XCTAssertEqual(moved, 0)
    }

    /// The reader looks for something else and comes back while a diagram is drawn.
    func testAReaderWhoScrollsAwayAndBackKeepsTheText() async throws {
        let page = try await openPage()
        let old = Self.above + Self.diagram + "Read this.\n\n" + Self.below
        try await openDrawn(page, old, count: 1)
        try await holdDiagrams(page)
        try await page.evaluate("scrollTo(0, scrollY + place('Read this.') - 5); render(\(quoted(old + Self.added))); var y = scrollY")
        try await page.wait(until: "held.length === 1", timeout: 60)
        for position in ["y - 400", "y"] {
            try await page.evaluate("scrollTo(0, \(position))")
            try await waitForFrames(page)
        }
        try await page.evaluate("held[0]()")
        try await waitUntilDrawn(page, count: 1)
        let top = try await page.evaluate("place('Read this.')") as? Double
        XCTAssertEqual(top ?? 99, 5, accuracy: 1.5)
    }

    private func openDrawn(_ page: PageHost, _ markdown: String, count: Int) async throws {
        try await page.evaluate("render(\(quoted(markdown)))")
        try await waitUntilDrawn(page, count: count)
    }

    /// From now on each finished diagram waits in `held` until the test lets it go. Newer versions of WebKit keep the text
    /// in place by themselves if only something above it changes, which would hide mistakes.
    private func holdDiagrams(_ page: PageHost, withoutHelp: Bool = true) async throws {
        try await page.evaluate("""
            if (\(withoutHelp)) document.head.insertAdjacentHTML('beforeend', '<style>* { overflow-anchor: none !important }</style>');
            var held = [];
            const draw = mermaid.render;
            mermaid.render = async (...all) => {
              const diagram = await draw.apply(mermaid, all);
              await new Promise(go => held.push(go));
              return diagram;
            };
            0
            """)
    }

    private func waitUntilDrawn(_ page: PageHost, count: Int) async throws {
        try await page.wait(until: "document.querySelectorAll('#content .mermaid svg').length === \(count)", timeout: 60)
        try await waitForFrames(page)
    }

    private func quoted(_ text: String) -> String {
        String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    }

    /// Returns how far the paragraph has moved on the screen.
    private func reload(_ page: PageHost, from old: String, to new: String, reading paragraph: String, at top: Int) async throws -> Double {
        try await page.evaluate("render(\(quoted(old)))")
        try await waitForFrames(page)
        try await page.evaluate("""
            scrollTo(0, scrollY + place(\(quoted(paragraph))) - \(top));
            var before = place(\(quoted(paragraph)));
            render(\(quoted(new)));
            var after = place(\(quoted(paragraph)));
            """)
        try await waitForFrames(page)
        let places = try await page.evaluate("[before, after, place(\(quoted(paragraph)))]") as? [Double] ?? []
        guard places.count == 3 else { return .infinity }
        XCTAssertEqual(places[0], Double(top), accuracy: 1.5, "The test should start at that place")
        return max(abs(places[1] - Double(top)), abs(places[2] - Double(top)))
    }

    private func openPage() async throws -> PageHost {
        let page = PageHost(markdown: "Start")
        // A change between light and dark would draw all diagrams again.
        for _ in 0..<500 where (try? page.webView) == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        try page.webView.appearance = NSAppearance(named: .aqua)
        try await page.wait(until: "document.querySelector('#content p')", timeout: 60)
        // The document is rendered once more when the page has finished loading.
        for _ in 0..<3000 where try page.webView.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        try await page.evaluate("""
            var bottom = () => document.documentElement.scrollHeight - document.documentElement.clientHeight;
            var place = text => Array.from(document.querySelectorAll('#content :is(p, li, td)')).findLast(block => block.textContent === text).getBoundingClientRect().top;
            """)
        try await waitForFrames(page)
        return page
    }

    private func waitForFrames(_ page: PageHost) async throws {
        try await page.evaluate("var framesDone = false; requestAnimationFrame(() => requestAnimationFrame(() => { framesDone = true; }));")
        try await page.wait(until: "framesDone", timeout: 60)
    }
}
