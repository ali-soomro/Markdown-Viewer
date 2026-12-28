import SwiftUI
import WebKit
import XCTest

private final class CountingRecovery: PageRecovery {
    private(set) var ends = 0

    override func processEnded() {
        super.processEnded()
        ends += 1
    }
}

/// Looks at the page before it when its own starts to load.
private final class LoadingCoordinator: WebView.Coordinator {
    private let old: WebView.Coordinator?
    private(set) var wasOldPageGone: Bool?

    init(before old: WebView.Coordinator?) { self.old = old }

    override func loadTemplate(for folder: URL) {
        if let old { wasOldPageGone = old.isRetired && old.webView != nil && old.webView?.window == nil }
        super.loadTemplate(for: folder)
    }
}

/// Lets the app answer a question by WebKit, and returns the answer. WebKit insists on exactly one, so it gets the first, or
/// a no if there is none, and the test fails if the app gives none or another one, even later.
@MainActor @discardableResult
private func answerOnce(_ decide: (WKNavigationActionPolicy) -> Void = { _ in },
                        app: (@escaping (WKNavigationActionPolicy) -> Void) -> Void) -> WKNavigationActionPolicy? {
    var answer: WKNavigationActionPolicy?, isOver = false
    app {
        if answer != nil || isOver { return XCTFail("The app should answer once, and at once") }
        answer = $0
    }
    isOver = true
    decide(answer ?? .cancel)
    if answer == nil { XCTFail("The app should answer") }
    return answer
}

private final class FinishingCoordinator: WebView.Coordinator {
    private(set) var finished: [WKNavigation?] = []

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished.append(navigation)
        super.webView(webView, didFinish: navigation)
    }

    override func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        answerOnce(decisionHandler) { super.webView(webView, decidePolicyFor: navigationAction, decisionHandler: $0) }
    }
}

private final class ImageRequest: NSObject, WKURLSchemeTask {
    let request = URLRequest(url: URL(string: "local-image:///?a.png")!)
    private(set) var isRefused = false

    func didReceive(_ response: URLResponse) { XCTFail("It should be refused") }
    func didReceive(_ data: Data) { XCTFail("It should be refused") }
    func didFinish() { XCTFail("It should be refused") }
    func didFailWithError(_ error: any Error) { isRefused = true }
}

/// Writes down what it is asked to do.
private final class RecordingPage: PageView {
    private(set) var requests: [String] = []
    private(set) var lastLoad: WKNavigation?

    override func stopLoading() {
        requests.append("stop")
        super.stopLoading()
    }

    override func loadHTMLString(_ html: String, baseURL: URL?) -> WKNavigation? {
        requests.append(html.isEmpty ? "load nothing" : "load the template")
        lastLoad = super.loadHTMLString(html, baseURL: baseURL)
        return lastLoad
    }

    override func evaluateJavaScript(_ script: String, completionHandler: (@MainActor @Sendable (Any?, (any Error)?) -> Void)? = nil) {
        requests.append("run a script")
        super.evaluateJavaScript(script, completionHandler: completionHandler)
    }
}

private final class TrackedMenu: NSMenu {
    private(set) var wasClosed = false

    /// Otherwise it would still fade out, and get clicks until then.
    override func cancelTrackingWithoutAnimation() { wasClosed = true }
}

/// Keeps a question by WebKit, so that the app can answer it later.
private final class QuestionHolder: NSObject, WKNavigationDelegate {
    private var held: (action: WKNavigationAction, decide: (WKNavigationActionPolicy) -> Void)?
    var action: WKNavigationAction? { held?.action }

    deinit { held?.decide(.cancel) }

    func ask(_ coordinator: WebView.Coordinator, about webView: WKWebView) -> WKNavigationActionPolicy? {
        guard let (action, decide) = held else { return nil }
        held = nil
        return answerOnce(decide) { coordinator.webView(webView, decidePolicyFor: action, decisionHandler: $0) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard held == nil else {
            decisionHandler(.cancel)
            return XCTFail("There should be only one question")
        }
        held = (navigationAction, decisionHandler)
    }
}

/// The document gets a new page when it moves to another folder, and when WebKit's process for the page ends.
@MainActor
final class PageRecoveryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("move \(UUID().uuidString)", isDirectory: true)
    private var old: URL { root.appendingPathComponent("old", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("new", isDirectory: true) }

    private let start = ContinuousClock.now
    private var document = MarkdownDocument(), recovery = CountingRecovery(), last = "start"

    override func setUpWithError() throws {
        for (folder, width) in [(old, 10), (new, 20)] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            try XCTUnwrap(image?.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("a.png"))
        }
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// The pictures have the same name but not the same width.
    func testLinksAndImagesFollowADocumentThatMoves() async throws {
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        for (text, folder) in [("before", new), ("after", old), ("later", old), ("again", new)] {
            update(page, to: text, in: folder)
            try await waitUntilShown(text, from: folder, on: page)
            let workspace = RecordingWorkspace(), file = folder.appendingPathComponent("other.md")
            try Data().write(to: file)
            try page.coordinator.workspace = workspace
            try await page.evaluate("document.querySelector('#content a').click()")
            for _ in 0..<1500 where workspace.requests.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(workspace.requests, ["open \(file.resolvingSymlinksInPath().absoluteString) in \(Bundle.main.bundlePath)"])
        }
    }

    /// Nobody has clicked on the page.
    func testTheArrowKeysScrollEachNewPage() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        try await assertThatAnArrowKeyScrolls(page)
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        try await assertThatAnArrowKeyScrolls(page)
        try await endProcess(of: page)
        try await waitUntilShown("text", from: new, on: page)
        try await assertThatAnArrowKeyScrolls(page)
    }

    /// The edit of the file with the new name only arrives if the new name has.
    func testAnEditOrANewNameKeepsThePage() async throws {
        for name in ["a.md", "b.md"] { try Data(markdown("before").utf8).write(to: old.appendingPathComponent(name)) }
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        let webView = try page.webView
        update(page, to: "before", in: old, name: "b.md")
        try await Task.sleep(nanoseconds: 500_000_000)
        try Data(markdown("after").utf8).write(to: old.appendingPathComponent("b.md"))
        try await waitUntilShown("after", from: old, on: page)
        XCTAssertIdentical(try page.webView, webView)
    }

    /// The two spellings of é are different on purpose. All this happens within a minute, whatever the real time is.
    func testAfterTheFourthEndOnlyAnEditBringsTheDocumentBack() async throws {
        let page = open("start", in: old)
        try await waitUntilShown("start", from: old, on: page)
        for (before, text) in [("caf\u{E9}", "cafe\u{301}"), ("cafe\u{301}", "caf\u{E9}")] {
            // An edit starts the count again, so these are never too many.
            for edit in ["one", before] {
                for _ in 1...3 {
                    try await endProcess(of: page)
                    try await waitUntilShown(last, from: old, on: page)
                }
                let webView = try page.webView
                update(page, to: edit, in: old)
                last = edit
                try await waitUntilShown(edit, from: old, on: page)
                XCTAssertIdentical(try page.webView, webView)
            }
            for _ in 1...3 {
                try await endProcess(of: page)
                try await waitUntilShown(last, from: old, on: page)
            }
            let webView = try page.webView
            try await endProcess(of: page, bringsNewPage: false)
            XCTAssertIdentical(try page.webView, webView)
            update(page, to: text, in: old)
            last = text
            try await waitUntilShown(text, from: old, on: page)
        }
    }

    /// After three ends the next one would be too many, and after four the window is empty.
    func testAMoveStartsTheCountAgain() async throws {
        for (count, folders) in [(3, [new]), (3, [new, old]), (4, [new])] {
            let page = open("text", in: old)
            try await waitUntilShown("text", from: old, on: page)
            for end in 1...count { try await endProcess(of: page, bringsNewPage: end < 4) }
            for (index, folder) in folders.enumerated() {
                if index > 0 { for _ in 1...3 { try await reportEnd(of: page, bringsNewPage: true) } }
                update(page, to: "text", in: folder)
                try await waitUntilShown("text", from: folder, on: page)
            }
            for end in 1...4 { try await reportEnd(of: page, bringsNewPage: end < 4) }
        }
    }

    func testAfterTooManyEndsOneEditMakesANewPageAndTheNextKeepsIt() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        for end in 1...4 { try await endProcess(of: page, bringsNewPage: end < 4) }
        let empty = try page.webView
        update(page, to: "after", in: old)
        try await waitUntilShown("after", from: old, on: page)
        let webView = try page.webView
        XCTAssertNotIdentical(webView, empty)
        update(page, to: "later", in: old)
        try await waitUntilShown("later", from: old, on: page)
        XCTAssertIdentical(try page.webView, webView)
    }

    /// SwiftUI only compares what there is when it updates the view.
    func testAnEditThatIsUndoneAtOnceBringsTheDocumentBackToo() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        for end in 1...4 { try await endProcess(of: page, bringsNewPage: end < 4) }
        let empty = try page.webView
        for text in ["other", "text"] { document.text = markdown(text) }
        for _ in 0..<1500 where (try? page.webView) ?? empty === empty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotIdentical(try page.webView, empty)
        try await waitUntilShown("text", from: old, on: page)
    }

    /// SwiftUI tells the view about the edit a moment later. It may also have made another object for the document before.
    func testAnEndRightAfterAnEditCountsForTheNewText() async throws {
        for isOtherObject in [false, true] {
            let page = open("before", in: old)
            try await waitUntilShown("before", from: old, on: page)
            for _ in 1...3 { try await reportEnd(of: page, bringsNewPage: true) }
            if isOtherObject {
                let webView = try page.webView
                weak var previous: MarkdownDocument?
                previous = document
                document = MarkdownDocument()
                update(page, to: "before", in: old)
                for _ in 0..<1500 where previous != nil { try await Task.sleep(nanoseconds: 20_000_000) }
                XCTAssertNil(previous, "The view should have the new object")
                XCTAssertIdentical(try page.webView, webView)
            }
            document.text = markdown("after")
            for end in 1...4 {
                try await reportEnd(of: page, bringsNewPage: end < 4)
                try await waitUntilShown("after", from: old, on: page)
            }
        }
    }

    /// The page stays, but nothing in it may hold on to the old text.
    func testThePageLetsGoOfADocumentThatWasReplaced() async throws {
        let page = open("before", in: old)
        try await waitUntilShown("before", from: old, on: page)
        weak var previous: MarkdownDocument?
        previous = document
        document = MarkdownDocument()
        update(page, to: "after", in: old)
        try await waitUntilShown("after", from: old, on: page)
        for _ in 0..<500 where previous != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(previous)
    }

    func testAPageThatIsGoneDoesNotAskForANewOne() async throws {
        let host = PageHost(WebView(markdown: "text", baseDirectory: nil, recovery: recovery))
        try await host.wait(until: "document.querySelector('#content p')", timeout: 60)
        let webView = try host.webView, coordinator = try host.coordinator
        coordinator.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 1)
        host.update(EmptyView())
        for _ in 0..<1500 where webView.window != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        coordinator.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 1)
    }

    /// SwiftUI makes the new page before it lets go of the old one.
    func testTheOldPageIsGoneBeforeTheNewOneLoads() async throws {
        var coordinators: [LoadingCoordinator] = []
        func pages(_ count: Int) -> some View {
            VStack {
                ForEach(0..<count, id: \.self) { _ in
                    WebView(markdown: "text", baseDirectory: self.old, newCoordinator: {
                        coordinators.append(LoadingCoordinator(before: coordinators.last))
                        return coordinators.last!
                    }, recovery: self.recovery)
                }
            }
        }
        let host = PageHost(pages(1))
        try await host.wait(until: "document.querySelector('#content p')", timeout: 60)
        XCTAssertEqual(coordinators.first?.isRetired, false)
        host.update(pages(2))
        for _ in 0..<1500 where coordinators.last?.wasOldPageGone == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(coordinators.last?.wasOldPageGone, true)
    }

    func testAPageStopsAsSoonAsThereIsANewOne() async throws {
        let page = PageHost(WebView(markdown: "[text](https://example.invalid/)", baseDirectory: old, recovery: recovery))
        try await page.wait(until: "document.querySelector('#content a')", timeout: 60)
        try await page.settle()
        let webView = try page.webView, coordinator = try page.coordinator, window = try XCTUnwrap(webView.window)
        for _ in 0..<500 where window.firstResponder !== webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertIdentical(window.firstResponder, webView)
        let field = NSTextField() // stands in for a control that WebKit adds
        webView.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertIdentical(window.firstResponder, try XCTUnwrap(field.currentEditor()))

        // WebKit asks about a click, and an image is being read.
        try Data(count: 2_500_000).write(to: old.appendingPathComponent("large.png"))
        let workspace = RecordingWorkspace(), clicks = QuestionHolder(), images = try XCTUnwrap(coordinator.images)
        let openFile = images.openFile, readPart = images.readPart, isReading = expectation(description: "An image is being read")
        weak var file: FileHandle?
        let answer = DispatchSemaphore(value: 0), opened = expectation(description: "Only one image is opened")
        defer { answer.signal() }
        coordinator.workspace = workspace
        webView.navigationDelegate = clicks
        try await page.evaluate("document.querySelector('#content a').click()")
        for _ in 0..<1500 where clicks.action == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        webView.navigationDelegate = coordinator
        images.openFile = {
            opened.fulfill() // fails the second time
            return openFile($0)
        }
        images.readPart = {
            file = $0
            isReading.fulfill() // fails the second time
            guard answer.wait(timeout: .now() + 60) == .success else {
                XCTFail("The test took too long")
                throw POSIXError(.ETIMEDOUT)
            }
            return try readPart($0, $1)
        }
        try await page.evaluate("new Image().src = 'local-image:///?large.png'; 0")
        await fulfillment(of: [opened, isReading], timeout: 60)
        XCTAssertEqual(images.running.count, 1)
        try await page.evaluate("window.isLate = false; 0")

        let newPage = WebView.Coordinator()
        newPage.recovery = recovery
        recovery.use(newPage, in: old)
        XCTAssertTrue(images.running.isEmpty, "Nobody needs the image any more")
        answer.signal()
        XCTAssertNil(webView.window, "It must not be seen, or get the keyboard or a click, however busy WebKit is")
        XCTAssertIdentical(window.firstResponder, window)
        XCTAssertEqual(clicks.ask(coordinator, about: webView), .cancel)
        XCTAssertEqual(workspace.requests, [])
        coordinator.pendingMarkdown = "late"
        coordinator.webView(webView, didFinish: coordinator.templateNavigation)
        // Nothing that is under way in the old page can go on once WebKit has an empty one in its place.
        for _ in 0..<1500 where webView.url?.absoluteString != "about:blank" || webView.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        let isAnswered = expectation(description: "The empty page answers")
        webView.evaluateJavaScript("[location.href, typeof isLate, typeof render, document.body.innerHTML].join()") { state, _ in
            XCTAssertEqual(state as? String, "about:blank,undefined,undefined,")
            isAnswered.fulfill()
        }
        await fulfillment(of: [isAnswered], timeout: 60)
        let late = ImageRequest()
        images.webView(webView, start: late)
        XCTAssertTrue(late.isRefused)
        for _ in 0..<1500 where file != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(file, "The app should be done with the image")
        coordinator.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 0)
        newPage.webViewWebContentProcessDidTerminate(webView)
        XCTAssertEqual(recovery.pages, 1)
    }

    func testTheMenuOfAPageClosesWhenItsProcessEnds() async throws {
        let page = open("text", in: old), menu = TrackedMenu()
        try await waitUntilShown("text", from: old, on: page)
        for _ in 1...3 { try await reportEnd(of: page, bringsNewPage: true) }
        try page.webView.willOpenMenu(menu, with: rightClick())
        XCTAssertFalse(menu.wasClosed)
        try await reportEnd(of: page, bringsNewPage: false)
        XCTAssertTrue(menu.wasClosed)
        let late = NSMenu()
        late.addItem(withTitle: "Open Link", action: nil, keyEquivalent: "")
        try page.webView.willOpenMenu(late, with: rightClick())
        XCTAssertEqual(late.items.count, 0, "macOS does not show an empty menu")
    }

    private func rightClick() throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testTheMenuOfAnOldPageCloses() async throws {
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let webView = try page.webView, event = try rightClick(), open = TrackedMenu(), late = TrackedMenu()
        for menu in [open, late] { menu.addItem(withTitle: "Open Link", action: nil, keyEquivalent: "") }
        webView.willOpenMenu(open, with: event)
        XCTAssertFalse(open.wasClosed)
        XCTAssertEqual(open.items.count, 1)
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        XCTAssertTrue(open.wasClosed)
        webView.willOpenMenu(late, with: event)
        XCTAssertEqual(late.items.count, 0, "macOS does not show an empty menu")
    }

    func testAnOldPageOnlyLoadsTheEmptyOne() async throws {
        let coordinator = WebView.Coordinator(), webView = RecordingPage(), questions = QuestionHolder()
        webView.navigationDelegate = coordinator
        coordinator.webView = webView
        coordinator.pendingMarkdown = "[text](about:blank)"
        coordinator.loadTemplate(for: old)
        for _ in 0..<1500 where !coordinator.bridgeReady || webView.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        webView.navigationDelegate = questions
        webView.evaluateJavaScript("document.querySelector('#content a').click()", completionHandler: nil)
        for _ in 0..<1500 where questions.action == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        coordinator.retire()
        let requests = webView.requests
        coordinator.webView(webView, didFinish: coordinator.templateNavigation)
        XCTAssertEqual(webView.requests, requests, "It should not render any more")
        XCTAssertEqual(questions.ask(coordinator, about: webView), .cancel, "Only the app may load that address")
        for _ in 0..<1500 where questions.action == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let load = try XCTUnwrap(questions.action)
        XCTAssertEqual(questions.ask(coordinator, about: webView), .allow)
        XCTAssertEqual(answerOnce { coordinator.webView(webView, decidePolicyFor: load, decisionHandler: $0) }, .cancel, "Only once")
        XCTAssertEqual(webView.requests, requests)
    }

    func testAPageWithoutAProcessLoadsNothingWhenItGoes() {
        let coordinator = WebView.Coordinator(), webView = RecordingPage()
        coordinator.webView = webView
        coordinator.webViewWebContentProcessDidTerminate(webView)
        coordinator.retire()
        XCTAssertEqual(webView.requests, ["stop"])
    }

    func testAnOldPageDoesNotLoadItsTemplateLate() async throws {
        let coordinator = FinishingCoordinator(), webView = RecordingPage(), decisions = QuestionHolder()
        webView.navigationDelegate = decisions
        coordinator.webView = webView
        coordinator.loadTemplate(for: old)
        for _ in 0..<1500 where decisions.action == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(decisions.action)
        webView.navigationDelegate = coordinator // WebKit also asks about the empty page, and insists on an answer.
        coordinator.retire()
        let emptyLoad = webView.lastLoad
        XCTAssertNotNil(emptyLoad)
        XCTAssertEqual(decisions.ask(coordinator, about: webView), .cancel)
        for _ in 0..<1500 where coordinator.finished.isEmpty || webView.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(webView.isLoading)
        XCTAssertEqual(coordinator.finished, [emptyLoad], "Only the empty page should load")
        XCTAssertEqual(webView.requests, ["load the template", "stop", "load nothing"])
    }

    func testThePageTakesTheKeyboardOnlyWhenNothingElseHasIt() async throws {
        let field = NSTextField()
        let page = open("text", in: old)
        try await waitUntilShown("text", from: old, on: page)
        let window = try XCTUnwrap(try page.webView.window), content = try XCTUnwrap(window.contentView)
        content.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        update(page, to: "text", in: new)
        try await waitUntilShown("text", from: new, on: page)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotNil(field.currentEditor(), "The field should still have the keyboard")
        XCTAssertIdentical(window.firstResponder, field.currentEditor())

        field.removeFromSuperview()
        for _ in 0..<500 where try window.firstResponder !== page.webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertIdentical(window.firstResponder, try page.webView)
    }

    func testOnlyTheLastMinuteCounts() {
        var time = start
        let recovery = PageRecovery(now: { time })
        recovery.show("text")
        for (second, pages) in [(0, 1), (30, 2), (59, 3), (61, 4), (62, 4), (200, 4)] {
            time = start + .seconds(second)
            recovery.processEnded()
            recovery.show("text") // the same, so it does not matter
            XCTAssertEqual(recovery.pages, pages, "\(second)")
        }
        recovery.show("edited") // Only this ends the wait after too many.
        XCTAssertEqual(recovery.pages, 5)
        recovery.processEnded()
        XCTAssertEqual(recovery.pages, 6)
    }

    func testTheFourthEndWithinAMinuteIsTooMany() {
        for (last, pages) in [(59.9, 3), (60, 4)] {
            var time = start
            let recovery = PageRecovery(now: { time })
            for second in [0, 15, 30, last] {
                time = start + .seconds(second)
                recovery.processEnded()
            }
            XCTAssertEqual(recovery.pages, pages, "\(last)")
        }
    }

    /// The old page can still report its end when the new one is there already.
    func testOnlyAPageInAnotherFolderStartsTheCountAgain() {
        let recovery = PageRecovery(now: { [start] in start })
        let webView = WKWebView(), pages = (0..<6).map { _ in WebView.Coordinator() }
        func end(_ page: WebView.Coordinator) -> Bool {
            let before = recovery.pages
            page.webViewWebContentProcessDidTerminate(webView)
            return recovery.pages > before
        }
        for (index, page) in pages.enumerated() {
            page.recovery = recovery
            recovery.use(page, in: index < 2 ? old : new)
            if index > 0 { XCTAssertFalse(end(pages[index - 1])) }
            XCTAssertEqual(end(page), index < 5, "\(index)")
        }
    }

    private func markdown(_ text: String) -> String { "[\(text)](other.md) ![](a.png)" }

    private func open(_ text: String, in folder: URL) -> PageHost {
        document.text = markdown(text)
        recovery = CountingRecovery(now: { [start] in start })
        return PageHost(content(in: folder, name: "a.md"))
    }

    private func update(_ page: PageHost, to text: String, in folder: URL, name: String = "a.md") {
        document.text = markdown(text)
        page.update(content(in: folder, name: name))
    }

    private func content(in folder: URL, name: String) -> ContentView {
        ContentView(document: document, fileURL: folder.appendingPathComponent(name), recovery: self.recovery)
    }

    private func processID(of page: PageHost) throws -> Int32 {
        try XCTUnwrap(try page.webView.value(forKey: "_webProcessIdentifier") as? Int32)
    }

    /// Kills the process of this test's own page.
    private func killProcess(of page: PageHost) throws {
        let id = try processID(of: page)
        guard id > 0, kill(id, SIGKILL) == 0 else { throw POSIXError(.ESRCH) }
    }

    /// Kills it as soon as there is one, and waits for the new page.
    private func endProcess(of page: PageHost, bringsNewPage: Bool = true, line: UInt = #line) async throws {
        for _ in 0..<1500 where try processID(of: page) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        let ends = recovery.ends
        try await expectNewPage(bringsNewPage, on: page, line: line) {
            try killProcess(of: page)
            for _ in 0..<1500 where recovery.ends == ends { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(recovery.ends, ends + 1, line: line)
        }
        guard !bringsNewPage else { return }
        let webView = try page.webView, pages = recovery.pages
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(recovery.pages, pages, "It should not be tried later either", line: line)
        XCTAssertIdentical(try page.webView, webView, line: line)
        XCTAssertEqual(try processID(of: page), 0, line: line)
    }

    /// Only says that the process has ended, as WebKit does.
    private func reportEnd(of page: PageHost, bringsNewPage: Bool, line: UInt = #line) async throws {
        try await expectNewPage(bringsNewPage, on: page, line: line) {
            try page.coordinator.webViewWebContentProcessDidTerminate(page.webView)
        }
    }

    /// The decision is made at once, and SwiftUI makes the new page later.
    private func expectNewPage(_ isExpected: Bool, on page: PageHost, line: UInt, after end: () async throws -> Void) async throws {
        let webView = try page.webView, pages = recovery.pages
        try await end()
        XCTAssertEqual(recovery.pages, isExpected ? pages + 1 : pages, line: line)
        guard isExpected else { return }
        for _ in 0..<1500 where (try? page.webView) ?? webView === webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotIdentical(try page.webView, webView, line: line)
    }

    private func assertThatAnArrowKeyScrolls(_ page: PageHost, line: UInt = #line) async throws {
        let window = try XCTUnwrap(try page.webView.window)
        for _ in 0..<500 where try window.firstResponder !== page.webView { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertIdentical(window.firstResponder, try page.webView, line: line)
        try await page.evaluate("document.body.style.height = '5000px'; scrollTo(0, 0); 0")
        try await page.wait(until: "scrollY === 0", timeout: 30, line: line)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        for _ in 0..<50 { // The page may not be ready for the first ones.
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                windowNumber: window.windowNumber, context: nil, characters: down,
                                                                charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125)))
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            if try await page.evaluate("scrollY > 0") as? Bool == true { return }
        }
        XCTFail("The arrow key should scroll the page", line: line)
    }

    private func waitUntilShown(_ text: String, from folder: URL, on page: PageHost, line: UInt = #line) async throws {
        let expected = [text, folder.appendingPathComponent("other.md").absoluteString]
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(expected), encoding: .utf8))
        try await page.wait(until: """
            (link => JSON.stringify([link?.textContent, link?.href]) === JSON.stringify(\(json)))(document.querySelector('#content a'))
              && document.querySelector('#content img').naturalWidth === \(folder == old ? 10 : 20)
            """, timeout: 30, line: line)
    }
}
