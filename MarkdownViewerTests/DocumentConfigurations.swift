import SwiftUI
import UniformTypeIdentifiers

/// SwiftUI hands this to a document but offers no public initializer, so build it from a struct with
/// the same stored properties.
enum DocumentConfigurations {
    private struct ReadFields {
        let contentType: UTType
        let file: FileWrapper
    }

    static func read(_ data: Data, contentType: UTType = .plainText) throws -> MarkdownDocument.ReadConfiguration {
        try convert(ReadFields(contentType: contentType, file: FileWrapper(regularFileWithContents: data)))
    }

    private struct LayoutChanged: Error {
        let type: Any.Type
    }

    private static func convert<Fields, Configuration>(_ fields: Fields) throws -> Configuration {
        guard MemoryLayout<Fields>.size == MemoryLayout<Configuration>.size else {
            throw LayoutChanged(type: Configuration.self)
        }
        return unsafeBitCast(fields, to: Configuration.self)
    }
}
