import SwiftUI
import UniformTypeIdentifiers

final class MarkdownDocument: ReferenceFileDocument {
    /// This is a viewer: saving would replace the file with a re-encoded copy of the decoded text. Without snapshots,
    /// there is nothing to save.
    typealias Snapshot = Never

    static var readableContentTypes: [UTType] {
        var types: [UTType] = [.plainText]
        if let md = UTType("net.daringfireball.markdown") { types.append(md) }
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        if let mdown = UTType(filenameExtension: "mdown") { types.append(mdown) }
        if let markdown = UTType(filenameExtension: "markdown") { types.append(markdown) }
        return types
    }

    @Published var text: String

    init() { self.text = "" }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { throw CocoaError(.fileReadCorruptFile) }
        self.text = str
    }

    func snapshot(contentType: UTType) throws -> Never { throw CocoaError(.fileWriteNoPermission) }

    func fileWrapper(snapshot: Never, configuration: WriteConfiguration) throws -> FileWrapper {}

    func reload(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return }
        if str != text { text = str }
    }
}

/// The document's error is not enough: when Save As replaces a file, AppKit deletes it before it asks the document for the
/// new contents, and Save can lead to Save As. AppKit offers both to the window before the document, so refuse here.
extension NSWindow {
    @objc func saveDocument(_ sender: Any?) {
        presentError(CocoaError(.fileWriteNoPermission))
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        saveDocument(sender)
    }
}
