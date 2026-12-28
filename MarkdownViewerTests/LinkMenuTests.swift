import WebKit
import XCTest

@MainActor
final class LinkMenuTests: XCTestCase {
    func testOpenLinkHandsTheLinkToTheSystemAndKeepsTheDocument() async throws {
        let address = "http://127.0.0.1/a"
        let page = PageHost(markdown: "[a link](\(address))")
        try await page.wait(until: "document.querySelector('#content a')")
        try await page.settle()
        var opened: [String] = []
        try page.coordinator.openURL = { opened.append($0.absoluteString) }
        let navigations = try NavigationRecorder(page)
        let click = try await rightClick(on: page)
        let chooser = OpenLinkChooser(click)
        try page.webView.uiDelegate = chooser
        try page.webView.rightMouseDown(with: click)
        try await navigations.assertRefused(address, on: page)
        XCTAssertEqual(opened, [address])
    }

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

/// Chooses "Open Link" in the menu WebKit is about to show, and keeps the menu from appearing.
@MainActor
private final class OpenLinkChooser: NSObject, WKUIDelegate {
    private let click: NSEvent

    init(_ click: NSEvent) { self.click = click }

    @objc(_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:)
    func webView(_ webView: WKWebView, proposed menu: NSMenu, element: Any?, userInfo: Any?, answer: @escaping (NSMenu?) -> Void) {
        // AppKit calls this just before it shows a menu.
        webView.willOpenMenu(menu, with: click)
        menu.update()
        if let item = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLink" }),
           item.isEnabled, !item.isHidden {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        answer(nil)
    }
}
