import SwiftUI
import XCTest

@MainActor
final class NeverWritesTests: XCTestCase {
    func testDocumentHasNothingToSave() {
        let document = MarkdownDocument()
        document.text = "“quote”"
        XCTAssertTrue(MarkdownDocument.Snapshot.self == Never.self)
        for type in MarkdownDocument.writableContentTypes {
            XCTAssertThrowsError(try document.snapshot(contentType: type)) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
            }
        }
    }

    /// Notes errors instead of showing them.
    private final class Window: NSWindow {
        var errors: [Error] = []

        required override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
            super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        }

        override func presentError(_ error: Error) -> Bool {
            errors.append(error)
            return false
        }
    }

    func testOnlyTheWindowOfAPageRefusesSaveAndSaveAs() async throws {
        // The commands are added to the window's class, so this uses one that no earlier run has changed.
        let ownClass: AnyClass = try XCTUnwrap(objc_allocateClassPair(Window.self, "Window \(UUID().uuidString)", 0))
        objc_registerClassPair(ownClass)
        let window = try XCTUnwrap(ownClass as? Window.Type)
            .init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let commands = [#selector(NSDocument.save(_:)), #selector(NSDocument.saveAs(_:))]
        for command in commands { XCTAssertFalse(window.responds(to: command)) }

        window.contentView = NSHostingView(rootView: WebView(markdown: "text", baseDirectory: nil))
        window.contentView?.layoutSubtreeIfNeeded()
        // SwiftUI may add the web view later.
        for _ in 0..<500 where !window.responds(to: commands[0]) { try await Task.sleep(nanoseconds: 10_000_000) }
        for command in commands {
            window.errors = []
            // The window itself, because AppKit asks the document before anything that comes after the window.
            guard window.responds(to: command) else { XCTFail("\(command) reaches the document"); continue }
            window.perform(command, with: nil)
            XCTAssertEqual(window.errors.map { ($0 as? CocoaError)?.code }, [.fileWriteNoPermission])
            // The About panel is one. Without a document, the menu must not offer the commands there.
            XCTAssertFalse(NSPanel.instancesRespond(to: command))
        }
    }

    /// The window's undo manager is the document's, and an undo step there marks the document as edited.
    func testTypingOnThePageLeavesNoUndoStepInTheWindow() async throws {
        let page = PageHost(markdown: "text")
        try await page.wait(until: "document.querySelector('#content p')")
        let typed = try await page.evaluate("""
            const field = document.body.appendChild(document.createElement('input'));
            field.focus();
            document.execCommand('insertText', false, 'x');
            field.value
            """) as? String
        XCTAssertEqual(typed, "x")
        // An undo step could still arrive after this, but not without an undo manager.
        XCTAssertNil(try page.webView.undoManager)
        let undoManager = try XCTUnwrap(page.webView.window?.undoManager)
        XCTAssertFalse(undoManager.canUndo)
    }
}
