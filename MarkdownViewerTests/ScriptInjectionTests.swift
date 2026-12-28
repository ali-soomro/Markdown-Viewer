import CryptoKit
import WebKit
import XCTest

/// Text in a document must never run as script in the page, or replace the page.
@MainActor
final class ScriptInjectionTests: XCTestCase {
    func testDiagramLabelCannotRunScript() async throws {
        let page = try await PageHost.recordingBlocked()
        page.update(markdown: """
        ```mermaid
        sequenceDiagram
            participant A as Alice<img src="data:,broken" onerror="window.__ran=1"> $$x$$
            A->>A: hello
        ```
        """)
        try await page.wait(until: "document.querySelector('#content .mermaid svg')")
        try await assertScriptBlocked("script-src-attr inline", on: page)
    }

    func testInlineEventHandlerInThePageDoesNotRun() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const c = document.getElementById('content');
          c.innerHTML = '<p onclick="window.__ran=1">x</p>';
          c.firstChild.dispatchEvent(new Event('click')); } 0
        """)
        try await assertScriptBlocked("script-src-attr inline", on: page)
    }

    func testInlineScriptElementDoesNotRun() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const s = document.createElement('script'); s.textContent = 'window.__ran=1'; document.body.append(s); } 0
        """)
        try await assertScriptBlocked("script-src-elem inline", on: page)
    }

    func testScriptFromElsewhereIsRefused() async throws {
        for (source, reported) in [("'http://127.0.0.1/x.js'", "http://127.0.0.1/x.js"),
                                   ("'https://127.0.0.1/x.js'", "https://127.0.0.1/x.js"),
                                   ("'data:text/javascript,window.__ran=1'", "data"),
                                   ("URL.createObjectURL(new Blob(['window.__ran=1']))", "blob")] {
            let page = try await PageHost.recordingBlocked()
            try await page.evaluate("{ const s = document.createElement('script'); s.src = \(source); document.body.append(s); } 0")
            try await assertScriptBlocked("script-src-elem \(reported)", on: page)
        }
    }

    func testTextCannotBeEvaluatedAsScript() async throws {
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("try { eval('window.__ran=1') } catch (_) {} 0")
        try await assertScriptBlocked("script-src eval", on: page)
    }

    /// Compares everything, so that nothing is added or lost unnoticed. That covers sources which a test cannot
    /// load without the internet, or which WebKit refuses for other reasons, such as local scripts.
    func testPolicyIsExactlyAsIntended() async throws {
        let page = try await PageHost.recordingBlocked()
        let policies = try await page.evaluate("Array.from(document.querySelectorAll('meta[http-equiv=Content-Security-Policy]'), meta => meta.content)") as? [String]
        XCTAssertEqual(policies?.count, 1)
        let policy = policies?.first
        var directives = try XCTUnwrap(policy).components(separatedBy: "; ")
        let script = directives.remove(at: try XCTUnwrap(directives.firstIndex { $0.hasPrefix("script-src ") }))
        let files = try ["markdown-it", "markdown-it-task-lists", "markdown-it-anchor", "highlight", "mermaid"].map { try bundledScript("\($0).min.js") }
            + [bundledScript("bridge.js")]
        let scripts = try await page.evaluate("Array.from(document.scripts, script => script.textContent)") as? [String]
        XCTAssertTrue(scripts == files, "The page must have the bundled scripts as they are")
        let hashes = files.map { "'sha256-\(Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString())'" }
        XCTAssertEqual(script, "script-src " + hashes.joined(separator: " "))
        XCTAssertEqual(directives, [
            "default-src 'none'",
            "style-src 'unsafe-inline' http: https: file: data:",
            "img-src http: https: file: data: local-image:",
            "font-src http: https: file: data:",
            "media-src http: https: data:",
            "base-uri 'none'",
            "form-action 'none'",
        ])
        // The policy does not apply to scripts that come before it.
        let first = try await page.evaluate("document.querySelector('meta[http-equiv=Content-Security-Policy], script').tagName") as? String
        XCTAssertEqual(first, "META")
        // WebKit ignores it anywhere else.
        let parent = try await page.evaluate("document.querySelector('meta[http-equiv=Content-Security-Policy]').parentElement.tagName") as? String
        XCTAssertEqual(parent, "HEAD")
        // The page must not hold a secret that lets other scripts run: styles in a document could read it.
        let attributes = try await page.evaluate("Array.from(document.scripts).flatMap(script => script.getAttributeNames())") as? [String]
        XCTAssertEqual(attributes, [])
    }

    func testPageCannotEmbedPagesOrSendAnything() async throws {
        let address = "http://127.0.0.1/"
        let page = try await PageHost.recordingBlocked()
        try await page.evaluate("""
        { const c = document.getElementById('content');
          c.innerHTML = '<iframe src="\(address)"></iframe><object data="\(address)"></object><base href="\(address)"><form action="\(address)"></form>';
          c.querySelector('form').submit();
          fetch('\(address)').catch(() => {}); } 0
        """)
        for directive in ["frame-src", "object-src", "base-uri", "form-action", "connect-src"] {
            // For frames only the start of the address is reported.
            try await page.wait(until: "window.__blocked.some(b => b.startsWith('\(directive) http://127.0.0.1'))")
        }
    }

    /// The HTML parser changes line endings before the script is compared with its hash.
    func testBundledScriptWithOtherLineEndingsIsAllowed() async throws {
        let script = WebView.inlineScript("window.a = 1\r\nwindow.b = 2\rwindow.c = 3\r")
        let webView = WKWebView()
        webView.loadHTMLString("""
        <meta http-equiv="Content-Security-Policy" content="script-src \(script.hash)">\(script.element)<p id="end">
        """, baseURL: nil)
        var sum: Int?
        for _ in 0..<250 where sum == nil {
            sum = try await webView.evaluateJavaScript("document.getElementById('end') ? (window.a + window.b + window.c || 0) : null") as? Int
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(sum, 6)
    }

    func testDiagramCannotRedirectThePage() async throws {
        try await forEachDestination { page, destination in
            page.update(markdown: self.redirect(to: destination))
            try await page.wait(until: "document.querySelector('#content .mermaid svg')", timeout: 30)
        }
    }

    /// The page is rendered when it is ready, and once more when it has loaded. WebKit has room for one redirect only, so
    /// each of the two renders gets its turn. Without an address the page is loaded again. Rendering because of that would bring the
    /// redirect back, and so on.
    func testDiagramInTheFirstDocumentCannotRedirectThePage() async throws {
        let folder = URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)
        for destination in ["about:blank", "http://127.0.0.1/", folder.absoluteString, nil] {
            let diagram = redirect(to: destination)
            for (first, last) in [(diagram, "plain"), ("plain", diagram)] {
                let coordinator = RecordingCoordinator()
                coordinator.lastMarkdown = last
                coordinator.firstFrame = "http://127.0.0.1/frame"
                defer { coordinator.answerFirstFrame() }
                let page = PageHost(WebView(markdown: first, baseDirectory: folder, newCoordinator: { coordinator }))
                // WebKit keeps a redirect until the page has loaded, so let that happen only after the first render is done.
                try await page.wait(until: "document.querySelector('#content \(first == diagram ? ".mermaid svg" : "p")')", timeout: 30)
                XCTAssertNil(coordinator.decisionsBeforeFinish, "The page has finished loading already")
                coordinator.answerFirstFrame()
                for _ in 0..<1500 where coordinator.decisions.count < 3 { try await Task.sleep(nanoseconds: 20_000_000) }
                try await Task.sleep(nanoseconds: 500_000_000) // An allowed navigation shows its page only a while after.
                XCTAssertEqual(coordinator.decisions.first?.policy, .allow, "The template")
                let refused = coordinator.decisions.dropFirst()
                XCTAssertEqual(refused.first?.url?.absoluteString, "http://127.0.0.1/frame")
                XCTAssertGreaterThan(refused.count, 1, "The diagram did not try to redirect")
                let expected = destination ?? coordinator.decisions.first?.url?.absoluteString
                for redirect in refused.dropFirst() { XCTAssertEqual(redirect.url?.absoluteString, expected) }
                for decision in refused { XCTAssertEqual(decision.policy, .cancel) }
                XCTAssertEqual(coordinator.commits, 1, "Only the template")
                XCTAssertEqual(coordinator.renders, 2)
                let (shown, gone) = last == diagram ? ("start", "plain") : ("plain", "start")
                try await page.wait(until: """
                    (text => text.includes('\(shown)') && !text.includes('\(gone)'))(document.getElementById('content').textContent)
                      && \(last == diagram ? "" : "!")document.querySelector('.mermaid')
                    """, timeout: 30)
            }
        }
    }

    func testAnotherLoadIsRefusedWhileTheTemplateIsLoading() async throws {
        let coordinator = RecordingCoordinator()
        coordinator.firstFrame = "http://127.0.0.1/frame"
        defer { coordinator.answerFirstFrame() }
        let page = PageHost(WebView(markdown: "start", baseDirectory: nil, newCoordinator: { coordinator }))
        for _ in 0..<500 where coordinator.answerForFirstFrame == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        try await page.wait(until: "document.querySelector('#content p')", timeout: 30)
        let own = try XCTUnwrap(coordinator.decisions.first?.url?.absoluteString)
        for (count, address) in [(3, "http://127.0.0.1/page"), (4, own)] {
            try await page.evaluate("location.\(address == own ? "reload()" : "href = '\(address)'"); 0")
            for _ in 0..<500 where coordinator.decisions.count < count { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertNil(coordinator.decisionsBeforeFinish, "The page has finished loading already, so this proves nothing")
        XCTAssertEqual(coordinator.decisions.map(\.policy), [.allow, .cancel, .cancel, .cancel])
        XCTAssertEqual(coordinator.decisions.map(\.url?.absoluteString), [own, "http://127.0.0.1/frame", "http://127.0.0.1/page", own])

        coordinator.answerFirstFrame()
        for _ in 0..<500 where coordinator.decisionsBeforeFinish == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(coordinator.decisionsBeforeFinish, 4)
        XCTAssertEqual(coordinator.commits, 1, "Only the template")
        try await page.wait(until: "document.querySelector('#content p')?.textContent === 'start'")
    }

    /// Rendering needs the element for the document, which WebKit may not have read yet when the scripts run.
    func testTheFirstRenderWaitsUntilThePageIsComplete() async throws {
        for isHeldBack in [false, true] {
            let coordinator = RecordingCoordinator()
            if isHeldBack { coordinator.firstScript = "document.addEventListener('DOMContentLoaded', event => event.stopImmediatePropagation());" }
            let page = PageHost(WebView(markdown: "start", baseDirectory: nil, newCoordinator: { coordinator }))
            try await page.wait(until: "document.querySelector('#content p')", timeout: 30)
            try await page.settle()
            XCTAssertEqual(coordinator.renders, isHeldBack ? 1 : 2, "One is for the message of the page, and one for the end of its load")
        }
    }

    /// WebKit would load a web address that is dropped on the page, maybe even before the template, and put text into fields.
    func testNothingCanBeDroppedOnThePage() async throws {
        for moment in ["before the template is loaded", "while WebKit asks about it", "after that"] {
            let coordinator = RecordingCoordinator(), isLoaded = moment == "after that"
            coordinator.holdsTemplate = moment == "before the template is loaded"
            coordinator.holdsQuestions = moment == "while WebKit asks about it"
            defer { coordinator.releaseQuestions() }
            let page = PageHost(WebView(markdown: "text", baseDirectory: nil, newCoordinator: { coordinator }))
            if !isLoaded {
                for _ in 0..<1500 where coordinator.heldTemplate == nil && coordinator.heldQuestions.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
            } else {
                try await page.wait(until: "document.querySelector('#content p')", timeout: 30)
                try await page.settle()
                try await page.evaluate("""
                document.getElementById('content').innerHTML = '<textarea style="position: fixed; inset: 0"></textarea>'; 0
                """)
            }
            let webView = try page.webView
            for (type, text) in [(NSPasteboard.PasteboardType.string, "dropped"), (.URL, "http://127.0.0.1/")] {
                XCTAssertEqual(coordinator.decisions.count, isLoaded ? 1 : 0)
                let drag = Drag(of: text, as: type, over: webView)
                XCTAssertEqual(webView.draggingEntered(drag), [])
                XCTAssertEqual(webView.draggingUpdated(drag), [])
                XCTAssertFalse(webView.prepareForDragOperation(drag))
                XCTAssertFalse(webView.performDragOperation(drag))
                webView.draggingExited(drag)
                XCTAssertEqual(drag.numberOfValidItemsForDrop, 3, "The drag goes on elsewhere")
                try await Task.sleep(nanoseconds: 500_000_000)
                guard isLoaded else { continue }
                let value = try await page.evaluate("document.querySelector('textarea').value") as? String
                XCTAssertEqual(value, "")
            }
            XCTAssertEqual(coordinator.decisions.count, isLoaded ? 1 : 0)
            XCTAssertEqual(coordinator.heldQuestions.count, moment == "while WebKit asks about it" ? 1 : 0)
            coordinator.releaseTemplate()
            coordinator.releaseQuestions()
            try await page.wait(until: "document.querySelector('#content \(isLoaded ? "textarea" : "p")')", timeout: 30)
            try await page.settle()
            XCTAssertEqual(coordinator.decisions.map(\.policy), [.allow], moment)
            XCTAssertEqual(coordinator.commits, 1, "Only the template")
        }
    }

    /// Not even one of the folder itself.
    func testALoadBeforeTheTemplateIsRefused() async throws {
        for address in ["http://127.0.0.1/", "file:///usr/", "file:///tmp/?x", "file:///tmp/"] {
            let coordinator = RecordingCoordinator()
            coordinator.competitor = URL(string: address)
            let page = PageHost(WebView(markdown: "start", baseDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true), newCoordinator: { coordinator }))
            try await page.wait(until: "document.querySelector('#content p')?.textContent === 'start'", timeout: 60)
            XCTAssertEqual(coordinator.decisions.first?.url, coordinator.competitor)
            XCTAssertEqual(coordinator.decisions.map(\.policy), [.cancel, .allow], address)
            XCTAssertEqual(coordinator.policyForARepeat, .cancel, "The template can only be loaded once")
            XCTAssertEqual(coordinator.commits, 1, "Only the template")
        }
    }

    /// Asks the app as WebKit does, while it waits for the question about its template.
    func testOnlyTheTemplateIsAllowedAndOnlyOnce() {
        let coordinator = WebView.Coordinator(), page = WKWebView()
        coordinator.webView = page
        coordinator.loadTemplate(for: URL(fileURLWithPath: "/tmp/a/../b", isDirectory: true))
        func answer(_ address: String, inMainFrame: Bool = true) -> WKNavigationActionPolicy? {
            var answer: WKNavigationActionPolicy?
            coordinator.webView(page, decidePolicyFor: FakeAction.to(address, inMainFrame: inMainFrame)) { answer = $0 }
            return answer
        }
        for address in ["http://127.0.0.1/tmp/b/", "file://server/tmp/b/", "file:///tmp/", "file:///tmp/b/c/", "file:///tmp/b/?x", "file:///tmp/b/#x"] {
            XCTAssertEqual(answer(address), .cancel, address)
        }
        XCTAssertEqual(answer("file:///tmp/b/", inMainFrame: false), .cancel)
        XCTAssertEqual(answer("file:///tmp/b/"), .allow)
        XCTAssertEqual(answer("file:///tmp/b/"), .cancel)
    }

    /// WebKit writes some addresses in another way before it asks the app about them.
    func testThePageOpensHoweverTheAddressOfTheFolderIsWritten() async throws {
        for address in ["file://localhost/tmp/a/", "file://%6cocalhost/tmp/a/", "file:///tmp/%2E/a/", "file:///tmp/b/%2e%2E/a/", "FILE:/tmp/a/",
                        "file://SERVER/tmp/a/", "file://user@server/tmp/a/"] {
            let page = PageHost(markdown: "[start](other.md)", baseDirectory: URL(string: address))
            try await page.wait(until: "document.querySelector('#content a')?.textContent === 'start'", timeout: 30)
            let link = try await page.evaluate("document.querySelector('#content a').href") as? String
            XCTAssertEqual(link, address.contains("user") ? "other.md" : "file:///tmp/a/other.md", address) // WebKit cannot use that one
        }
    }

    func testThePageOpensInAFolderWithAnyNameAndFindsWhatIsThere() async throws {
        let names = ["a b", "50% #1?", "caf\u{E9}", "cafe\u{301}", "%20", "~'\"<>[]{}|^`\\", "😀", "C:", "a\nb", "a/../b", "./a"]
        for name in names {
            let folder = URL(fileURLWithPath: "/tmp/" + name, isDirectory: true)
            let page = PageHost(markdown: "[start](other.md)", baseDirectory: folder)
            try await page.wait(until: "document.querySelector('#content a')?.textContent === 'start'", timeout: 30)
            let address = try await page.evaluate("document.querySelector('#content a').href") as? String
            XCTAssertEqual(address, folder.appendingPathComponent("other.md").standardized.absoluteString, name)
        }
    }

    private func redirect(to destination: String?) -> String {
        let content = destination.map { "0,\($0)" } ?? "0"
        return """
        start

        ```mermaid
        sequenceDiagram
            participant A as Alice<meta http-equiv="refresh" content="\(content)"> $$x$$
            A->>A: hello
        ```
        """
    }

    func testPageScriptCannotNavigateAway() async throws {
        try await forEachDestination { page, destination in
            try await page.evaluate("location.href = '\(destination)'; 0")
        }
    }

    func testNoKindOfAddressReplacesThePage() async throws {
        let page = try await PageHost.recordingBlocked()
        let navigations = try NavigationRecorder(page)
        for address in ["http://127.0.0.1/", "https://127.0.0.1/", "data:text/html,elsewhere", "file:///", "blob:null/x"] {
            try page.webView.load(URLRequest(url: try XCTUnwrap(URL(string: address))))
            try await navigations.assertRefused(address, on: page)
        }
    }

    func testReloadIsRefused() async throws {
        let page = try await PageHost.recordingBlocked()
        let navigations = try NavigationRecorder(page)
        let address = try XCTUnwrap(try page.webView.url?.absoluteString)
        try page.webView.reload()
        try await navigations.assertRefused(address, on: page)
    }

    /// The policy does not stop a frame that brings its own text along.
    func testFrameWithItsOwnTextIsRefused() async throws {
        let page = try await PageHost.recordingBlocked()
        let navigations = try NavigationRecorder(page)
        try await page.evaluate("""
        { const f = document.createElement('iframe'); f.srcdoc = 'elsewhere'; document.getElementById('content').append(f); } 0
        """)
        try await navigations.assertRefused("about:srcdoc", on: page)
        let shown = try await page.evaluate("document.querySelector('iframe').contentDocument?.body?.textContent ?? ''") as? String
        XCTAssertEqual(shown, "")
    }

    func testDiagramsStillWork() async throws {
        let page = try await PageHost.loaded(markdown: """
        ```mermaid
        graph TD
            A[One] --> B[Two]
        ```

        ```mermaid
        sequenceDiagram
            A->>B: hello
        ```
        """)
        // The diagram's own <style> must still apply: without it, its boxes are black.
        try await page.wait(until: """
            document.querySelectorAll('#content .mermaid svg').length === 2
              && !['', 'rgb(0, 0, 0)'].includes(getComputedStyle(document.querySelector('#content .mermaid .node rect')).fill)
            """, timeout: 30)
    }

    func testCodeIsColoredInLightAndDarkMode() async throws {
        let page = try await PageHost.loaded(markdown: "```swift\nlet x = 1\n```")
        try await page.wait(until: "document.querySelector('#content .hljs-keyword')")
        for (appearance, color) in [(NSAppearance.Name.aqua, "rgb(215, 58, 73)"), (.darkAqua, "rgb(255, 123, 114)")] {
            try page.webView.appearance = NSAppearance(named: appearance)
            try await page.wait(until: "(k => k && getComputedStyle(k).color === '\(color)')(document.querySelector('#content .hljs-keyword'))")
        }
    }

    /// Tries to leave a page for each place, and checks that the document stays and still works.
    private func forEachDestination(line: UInt = #line, _ leave: (PageHost, String) async throws -> Void) async throws {
        for destination in ["about:blank", "http://127.0.0.1/", "https://127.0.0.1/"] {
            let page = try await PageHost.recordingBlocked()
            let navigations = try NavigationRecorder(page)
            try await page.evaluate("window.__same = true; 0")
            try await leave(page, destination)
            try await navigations.assertRefused(destination, on: page, line: line)
            page.update(markdown: "still here after \(destination)")
            try await page.wait(until: "window.__same && document.getElementById('content').textContent.includes('after \(destination)')", line: line)
        }
    }

    /// The text of a script in the app's resources, as the HTML parser reads it from the page.
    private func bundledScript(_ name: String) throws -> String {
        let folder = try XCTUnwrap(Bundle(for: WebView.Coordinator.self).url(forResource: "Resources", withExtension: nil))
        let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        return "\n\(source)\n".replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Waits until exactly this was blocked, or the script ran.
    private func assertScriptBlocked(_ expected: String, on page: PageHost, line: UInt = #line) async throws {
        try await page.wait(until: "window.__blocked.includes('\(expected)') || window.__ran", line: line)
        let ran = try await page.evaluate("Boolean(window.__ran)") as? Bool
        XCTAssertEqual(ran, false, "Script from the document ran in the page", line: line)
    }
}

/// A question by WebKit that a test makes up.
private final class FakeAction: WKNavigationAction {
    private final class Frame: WKFrameInfo {
        var isMain = true
        override var isMainFrame: Bool { isMain }
    }

    /// WebKit cannot clean up what it has not made, so these stay.
    private static var all: [NSObject] = []
    private var address: URLRequest?
    private let frame = Frame()

    static func to(_ address: String, inMainFrame: Bool) -> FakeAction {
        let action = FakeAction()
        action.address = URL(string: address).map { URLRequest(url: $0) }
        action.frame.isMain = inMainFrame
        all += [action, action.frame]
        return action
    }

    override var request: URLRequest { address ?? URLRequest(url: URL(fileURLWithPath: "/")) }
    override var targetFrame: WKFrameInfo? { frame }
    override var navigationType: WKNavigationType { .other }
}

/// Something that is dragged over the middle of a view.
private final class Drag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = .every
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 3
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(of text: String, as type: NSPasteboard.PasteboardType, over view: NSView) {
        draggingPasteboard.declareTypes([type], owner: nil)
        draggingPasteboard.setString(text, forType: type)
        draggingDestinationWindow = view.window
        draggingLocation = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    deinit { draggingPasteboard.releaseGlobally() }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
