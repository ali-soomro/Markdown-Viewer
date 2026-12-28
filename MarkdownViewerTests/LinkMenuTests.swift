import WebKit
import XCTest

/// The context menu of a link must not offer a command that does nothing.
@MainActor
final class LinkMenuTests: XCTestCase {
    func testMenuHasNoCommandToOpenALinkInThePage() async throws {
        let page = PageHost(markdown: "[a link](https://example.invalid/)")
        try await page.wait(until: "document.querySelector('#content a')")
        try await page.settle()
        let catcher = MenuCatcher()
        try page.webView.uiDelegate = catcher
        let click = try await rightClick(on: page)
        try page.webView.rightMouseDown(with: click)
        for _ in 0..<250 where catcher.menu == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        try check(XCTUnwrap(catcher.menu), of: page.webView, after: click)
    }

    private func check(_ menu: NSMenu, of webView: WKWebView, after click: NSEvent) {
        XCTAssertTrue(commands(menu).contains("WKMenuItemIdentifierOpenLink"), "WebKit's menu changed, so this proves nothing")

        // AppKit calls this just before it shows the menu.
        webView.willOpenMenu(menu, with: click)
        XCTAssertFalse(commands(menu).contains("WKMenuItemIdentifierOpenLink"))
        XCTAssertTrue(commands(menu).contains("WKMenuItemIdentifierCopyLink"))
    }

    private func commands(_ menu: NSMenu) -> [String] { menu.items.compactMap { $0.identifier?.rawValue } }

    private func rightClick(on page: PageHost) async throws -> NSEvent {
        let position = try await page.evaluate("(r => [r.left + 5, r.top + 5])(document.querySelector('#content a').getBoundingClientRect())")
        let point = try XCTUnwrap(position as? [Double])
        let webView = try page.webView
        let y = webView.isFlipped ? point[1] : webView.bounds.height - point[1]
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: webView.convert(NSPoint(x: point[0], y: y), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: webView.window?.windowNumber ?? 0,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
}

/// Takes the menu WebKit is about to show and never answers, so that it does not appear.
@MainActor
private final class MenuCatcher: NSObject, WKUIDelegate {
    private(set) var menu: NSMenu?
    /// WebKit raises an exception if this is released without having been called.
    private static var unanswered: ((NSMenu?) -> Void)?

    @objc(_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:)
    func webView(_ webView: WKWebView, proposed menu: NSMenu, element: Any?, userInfo: Any?, answer: @escaping (NSMenu?) -> Void) {
        self.menu = menu
        Self.unanswered = answer
    }
}
