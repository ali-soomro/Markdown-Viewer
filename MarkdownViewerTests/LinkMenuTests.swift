import WebKit
import XCTest

@MainActor
final class LinkMenuTests: XCTestCase {
    func testOpenLinkHandsTheLinkToTheSystemAndKeepsTheDocument() async throws {
        let address = "http://127.0.0.1/a"
        let page = PageHost(markdown: "[a link](\(address))")
        try await page.wait(until: "document.querySelector('#content a')")
        try await page.settle()
        let workspace = RecordingWorkspace()
        try page.coordinator.workspace = workspace
        let navigations = try NavigationRecorder(page)
        let link = try await page.evaluate("(r => [r.left + 5, r.top + 5])(document.querySelector('#content a').getBoundingClientRect())")
        let click = try rightClick(at: XCTUnwrap(link as? [Double]), in: page)
        let menu = MenuReader(click, choosing: "WKMenuItemIdentifierOpenLink")
        defer { withExtendedLifetime(menu) {} } // WebKit does not keep it.
        try page.webView.uiDelegate = menu
        try page.webView.rightMouseDown(with: click)
        try await navigations.assertRefused(address, on: page)
        XCTAssertEqual(workspace.requests, ["open \(address)"])
    }

    /// The page can only be loaded once, so the command would do nothing.
    func testReloadIsNotOffered() async throws {
        let page = PageHost(markdown: "text")
        try await page.wait(until: "document.querySelector('#content p')")
        try await page.settle()
        let click = try rightClick(at: [450, 600], in: page) // far below the text
        let menu = MenuReader(click)
        defer { withExtendedLifetime(menu) {} } // WebKit does not keep it.
        try page.webView.uiDelegate = menu
        try page.webView.rightMouseDown(with: click)
        for _ in 0..<250 where menu.visible == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(menu.proposed?.contains("WKMenuItemIdentifierReload"), true, "WebKit's own menu should have it")
        XCTAssertEqual(menu.visible?.contains("WKMenuItemIdentifierReload"), false)
    }

    private func rightClick(at point: [Double], in page: PageHost) throws -> NSEvent {
        let webView = try page.webView
        let y = webView.isFlipped ? point[1] : webView.bounds.height - point[1]
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: webView.convert(NSPoint(x: point[0], y: y), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: webView.window?.windowNumber ?? 0,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
}

/// Reads the menu WebKit is about to show, can choose a command in it, and keeps it from appearing.
@MainActor
private final class MenuReader: NSObject, WKUIDelegate {
    private let click: NSEvent
    private let choice: String?
    /// The identifiers of the commands in WebKit's menu, and of those a user would see, once there was a menu.
    private(set) var proposed: [String]?
    private(set) var visible: [String]?

    init(_ click: NSEvent, choosing choice: String? = nil) {
        self.click = click
        self.choice = choice
    }

    @objc(_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:)
    func webView(_ webView: WKWebView, proposed menu: NSMenu, element: Any?, userInfo: Any?, answer: @escaping (NSMenu?) -> Void) {
        proposed = menu.items.compactMap { $0.identifier?.rawValue }
        // AppKit calls this just before it shows a menu.
        webView.willOpenMenu(menu, with: click)
        menu.update()
        let items = menu.items.filter { !$0.isHidden }
        visible = items.compactMap { $0.identifier?.rawValue }
        if let choice, let item = items.first(where: { $0.identifier?.rawValue == choice }), item.isEnabled {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        answer(nil)
    }
}
