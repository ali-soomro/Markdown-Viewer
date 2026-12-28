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

    /// Notes saves instead of making them.
    private class Document: NSDocument {
        static var saves = 0

        override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                           completionHandler: @escaping (Error?) -> Void) {
            Self.saves += 1
            completionHandler(nil)
        }
    }

    func testDocumentOfAPageRefusesEverySave() async throws {
        // The refusal replaces this in the class, so put it back for the next run in the same process.
        let save = #selector(NSDocument.save(to:ofType:for:completionHandler:))
        let original = try XCTUnwrap(class_getMethodImplementation(Document.self, save))
        defer { class_replaceMethod(Document.self, save, original, nil) }
        Document.saves = 0

        let document: NSDocument = Document()
        NSDocumentController.shared.addDocument(document)
        defer { NSDocumentController.shared.removeDocument(document) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebView(markdown: "text", baseDirectory: nil))
        window.contentView?.layoutSubtreeIfNeeded()
        // SwiftUI may add the web view later.
        for _ in 0..<500 where class_getMethodImplementation(Document.self, save) == original {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let operations: [NSDocument.SaveOperationType] = [
            .saveOperation, .saveAsOperation, .saveToOperation,
            .autosaveInPlaceOperation, .autosaveElsewhereOperation, .autosaveAsOperation,
        ]
        for operation in operations {
            var errors: [Error?] = []
            document.save(to: URL(fileURLWithPath: "/dev/null"), ofType: "", for: operation) { errors.append($0) }
            XCTAssertEqual(errors.map { ($0 as? CocoaError)?.code }, [.fileWriteNoPermission])
        }
        XCTAssertEqual(Document.saves, 0)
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
