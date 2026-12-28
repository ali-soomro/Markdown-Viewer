import SwiftUI
import UniformTypeIdentifiers

final class MarkdownDocument: ReferenceFileDocument {
    typealias Snapshot = String

    static let filenameExtensions = ["md", "markdown", "mdown", "mkd"]

    static var readableContentTypes: [UTType] { contentTypes { UTType(filenameExtension: $0) } }

    /// Looking up an extension finds the type of the files the system would hand over: the one in Info.plist,
    /// or another app's type if the system prefers that.
    static func contentTypes(typeForExtension: (String) -> UTType?) -> [UTType] {
        let markdown = [UTType("net.daringfireball.markdown")] + filenameExtensions.map(typeForExtension)
        return [.plainText] + markdown.compactMap { $0 }
    }

    @Published var text: String

    init() { self.text = "" }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { throw CocoaError(.fileReadCorruptFile) }
        self.text = str
    }

    func snapshot(contentType: UTType) throws -> String { text }

    func fileWrapper(snapshot: String, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(snapshot.utf8))
    }

    func reload(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return }
        if str != text { text = str }
    }
}
