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

    /// Extensions may share a type, so compare the whole list: a missing extension makes it shorter. An
    /// extension that no app declares still has a type, made up by the system.
    func testReadsTheTypeOfEveryExtension() throws {
        XCTAssertEqual(MarkdownDocument.filenameExtensions, ["md", "markdown", "mdown", "mkd"])
        // Installing an app can change the types at any time, so look them up before and after.
        var expected: [UTType], actual: [UTType]
        repeat {
            expected = try typesFromTheSystem()
            actual = MarkdownDocument.readableContentTypes
        } while try typesFromTheSystem() != expected
        XCTAssertEqual(actual, expected)
    }

    private func typesFromTheSystem() throws -> [UTType] {
        let markdown = [UTType("net.daringfireball.markdown")].compactMap { $0 }
        let forExtensions = try MarkdownDocument.filenameExtensions.map { try XCTUnwrap(UTType(filenameExtension: $0)) }
        return [.plainText] + markdown + forExtensions
    }

    private func declarations(_ key: String) throws -> [NSDictionary] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Info", withExtension: "plist"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap((plist as? [String: Any])?[key] as? [NSDictionary], key)
    }
}
