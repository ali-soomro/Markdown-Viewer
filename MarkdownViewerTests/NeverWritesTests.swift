import AppKit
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
        override func presentError(_ error: Error) -> Bool {
            errors.append(error)
            return false
        }
    }

    func testOnlyTheWindowOfAPageRefusesSaveAndSaveAs() async throws {
        let page = PageHost(markdown: "text")
        // SwiftUI may add the web view later.
        for _ in 0..<500 where (try? page.webView) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        // The window it was made in, and one that notes the errors.
        let first = try XCTUnwrap(page.webView.window)
        let window = Window(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(try page.webView)
        for command in [#selector(NSDocument.save(_:)), #selector(NSDocument.saveAs(_:))] {
            window.errors = []
            XCTAssertTrue(first.responds(to: command))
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
