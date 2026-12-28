import AppKit
import XCTest

@MainActor
final class NeverWritesTests: XCTestCase {
    func testDocumentHasNothingToSave() {
        let document = MarkdownDocument()
        document.text = "“quote”"
        XCTAssertThrowsError(try document.snapshot(contentType: .plainText)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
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

    func testWindowRefusesSaveAndSaveAs() {
        for command in [#selector(NSDocument.save(_:)), #selector(NSDocument.saveAs(_:))] {
            let window = Window(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            XCTAssertTrue(window.tryToPerform(command, with: nil))
            XCTAssertEqual(window.errors.map { ($0 as? CocoaError)?.code }, [.fileWriteNoPermission])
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
