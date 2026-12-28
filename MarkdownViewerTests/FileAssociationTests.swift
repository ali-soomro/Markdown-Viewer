import UniformTypeIdentifiers
import XCTest

/// Checks what the app declares. What Finder does with it also depends on the other apps on the machine.
final class FileAssociationTests: XCTestCase {
    /// Newer versions of macOS declare the first type themselves, for md and markdown only, and then ignore
    /// the app's declaration of it. Other extensions work only on a type that the app owns.
    func testExtraExtensionsAreOnATypeTheAppExports() throws {
        XCTAssertEqual(try declarations("UTImportedTypeDeclarations"), [[
            "UTTypeIdentifier": "net.daringfireball.markdown",
            "UTTypeDescription": "Markdown",
            "UTTypeConformsTo": ["public.plain-text"],
            "UTTypeTagSpecification": [
                "public.filename-extension": ["md", "markdown"],
                "public.mime-type": ["text/markdown"]
            ]
        ]])
        XCTAssertEqual(try declarations("UTExportedTypeDeclarations"), [[
            "UTTypeIdentifier": "com.ali.markdownviewer.markdown-alt",
            "UTTypeDescription": "Markdown",
            "UTTypeConformsTo": ["net.daringfireball.markdown"],
            "UTTypeTagSpecification": ["public.filename-extension": ["mdown", "mkd"]]
        ]])
    }

    func testDeclaredTypesAreAssociated() throws {
        XCTAssertEqual(try declarations("CFBundleDocumentTypes"), [[
            "CFBundleTypeName": "Markdown Document",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Default",
            "LSItemContentTypes": ["net.daringfireball.markdown", "com.ali.markdownviewer.markdown-alt"]
        ]])
    }

    func testReadsTheTypeOfEveryExtension() {
        let lookUp = MarkdownDocument.typeForExtension
        defer { MarkdownDocument.typeForExtension = lookUp }
        let types: [String: UTType] = ["md": .png, "markdown": .jpeg, "mdown": .gif, "mkd": .pdf]
        MarkdownDocument.typeForExtension = { types[$0] }
        let readable = MarkdownDocument.readableContentTypes
        XCTAssertEqual(readable.first, .plainText)
        XCTAssertEqual(readable.suffix(4), [.png, .jpeg, .gif, .pdf])
        // Whichever app's type the system prefers, and even if it has to make one up, it is for this extension.
        for name in types.keys {
            XCTAssertEqual(lookUp(name)?.tags[.filenameExtension]?.contains(name), true, name)
        }
    }

    private func declarations(_ key: String) throws -> [NSDictionary] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Info", withExtension: "plist"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap((plist as? [String: Any])?[key] as? [NSDictionary], key)
    }
}
