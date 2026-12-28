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

    /// Would save if it could.
    private class Document: NSDocument {
        override func data(ofType typeName: String) throws -> Data { Data("new".utf8) }
    }

    func testEverySaveIsRefusedBeforeItTouchesAFile() throws {
        let save = try XCTUnwrap(class_getInstanceMethod(NSDocument.self, #selector(NSDocument.save(to:ofType:for:completionHandler:))))
        let original = method_getImplementation(save)
        defer { method_setImplementation(save, original) }
        NSDocument.refuseEverySave()

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("old".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let before = try FileManager.default.attributesOfItem(atPath: file.path) as NSDictionary
        let operations: [NSDocument.SaveOperationType] = [
            .saveOperation, .saveAsOperation, .saveToOperation,
            .autosaveInPlaceOperation, .autosaveElsewhereOperation, .autosaveAsOperation,
        ]
        for operation in operations {
            var errors: [Error?] = []
            Document().save(to: file, ofType: "public.plain-text", for: operation) { errors.append($0) }
            XCTAssertEqual(errors.map { ($0 as? CocoaError)?.code }, [.fileWriteNoPermission])
        }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path) as NSDictionary, before)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "old")
    }

    /// The app refuses saves for all documents at once, so SwiftUI's own must not have another way to save.
    func testTheDocumentsOfSwiftUISaveLikeAllOthers() throws {
        let save = #selector(NSDocument.save(to:ofType:for:completionHandler:))
        let ofAll = class_getMethodImplementation(NSDocument.self, save)
        for name in ["SwiftUI.PlatformDocument", "SwiftUI.FileWrapperPlatformDocument"] {
            let type: AnyClass = try XCTUnwrap(NSClassFromString(name), "SwiftUI has other documents now, so check how they save")
            XCTAssertTrue(type.isSubclass(of: NSDocument.self))
            XCTAssertEqual(class_getMethodImplementation(type, save), ofAll)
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
