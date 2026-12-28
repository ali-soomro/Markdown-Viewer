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
        if let mkd = UTType(filenameExtension: "mkd") { types.append(mkd) }
        if let markdown = UTType(filenameExtension: "markdown") { types.append(markdown) }
        return types
    }

    @Published var text: String

    init() { self.text = "" }

    /// Only passes the file on, because tests cannot make a configuration.
    convenience init(configuration: ReadConfiguration) throws { try self.init(file: configuration.file) }

    init(file: FileWrapper) throws {
        guard let data = file.regularFileContents
        else { throw CocoaError(.fileReadCorruptFile) }
        self.text = TextDecoder.decode(data)
    }

    func snapshot(contentType: UTType) throws -> Never { throw CocoaError(.fileWriteNoPermission) }

    func fileWrapper(snapshot: Never, configuration: WriteConfiguration) throws -> FileWrapper {}

    func reload(from url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let str = TextDecoder.decode(data)
        if !str.hasSameScalars(as: text) { text = str }
    }
}

extension NSDocument {
    /// The error from `MarkdownDocument` is not enough: when a save replaces a file, AppKit can delete that file before
    /// it asks for the new contents. Every save to a place that the user picks goes through this method, also the one
    /// that closing an unsaved copy offers. SwiftUI makes the documents, so replace the method for all of them.
    static func refuseEverySave() {
        guard let refusal = class_getInstanceMethod(self, #selector(refuse(_:ofType:for:completionHandler:))) else { return }
        class_replaceMethod(NSDocument.self, #selector(save(to:ofType:for:completionHandler:)),
                            method_getImplementation(refusal), method_getTypeEncoding(refusal))
    }

    @objc private func refuse(_ url: URL, ofType typeName: String, for saveOperation: SaveOperationType,
                              completionHandler: @escaping (Error?) -> Void) {
        completionHandler(CocoaError(.fileWriteNoPermission))
    }
}

extension String {
    /// Unlike `==`, tells é from e with a combining accent. As link targets the two name different files.
    func hasSameScalars(as other: String) -> Bool { utf8.elementsEqual(other.utf8) }
}

/// Turns the bytes of a file into text. Unreadable characters become U+FFFD, so this never fails.
enum TextDecoder {
    static func decode(_ data: Data) -> String {
        // UTF-32 goes first because its little-endian mark starts with the UTF-16 one. Text does not begin with U+0000.
        if data.starts(with: [0xFF, 0xFE, 0, 0]) { return decode(data.dropFirst(4), as: UTF32.self, bigEndian: false) }
        if data.starts(with: [0, 0, 0xFE, 0xFF]) { return decode(data.dropFirst(4), as: UTF32.self, bigEndian: true) }
        if data.starts(with: [0xFF, 0xFE]) { return decode(data.dropFirst(2), as: UTF16.self, bigEndian: false) }
        if data.starts(with: [0xFE, 0xFF]) { return decode(data.dropFirst(2), as: UTF16.self, bigEndian: true) }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if let text = String(data: data, encoding: .utf8) { return text }
        return isDamagedUTF8(data) ? String(decoding: data, as: UTF8.self) : decodeWindows1252(data)
    }

    private static func decode<Encoding: UnicodeCodec>(_ data: Data, as encoding: Encoding.Type,
                                                       bigEndian: Bool) -> String
    where Encoding.CodeUnit: FixedWidthInteger {
        let bytes = Array(data)
        let size = MemoryLayout<Encoding.CodeUnit>.size
        // The division drops bytes at the end that are not a whole code unit.
        let units = (0..<bytes.count / size).map { index in
            let unit = bytes[index * size..<(index + 1) * size].reduce(0) { $0 << 8 | Encoding.CodeUnit($1) }
            return bigEndian ? unit : unit.byteSwapped
        }
        return String(decoding: units, as: encoding)
    }

    /// Compares how many multi-byte characters only make sense as UTF-8 with how many places are not UTF-8.
    /// In Windows-1252 text, nearly all accented letters and curly quotes are of the second kind.
    private static func isDamagedUTF8(_ data: Data) -> Bool {
        let bytes = Array(data)
        var parser = Unicode.UTF8.ForwardParser()
        var input = bytes.makeIterator()
        var start = 0
        var characters = 0
        var badPlaces = 0
        var isAfterBadBytes = false
        while true {
            let length: Int
            let isWhole: Bool
            switch parser.parseScalar(from: &input) {
            case .valid(let character): (length, isWhole) = (character.count, true)
            case .error(let badLength): (length, isWhole) = (badLength, false)
            case .emptyInput: return characters >= badPlaces
            }
            let end = start + length
            defer { (start, isAfterBadBytes) = (end, !isWhole) }
            if !isWhole && !isAfterBadBytes { badPlaces += 1 }
            if startsWithMojibake(bytes[start...])
                || isWhole && length > 1 && !couldEndWindows1252Word(bytes[end - 1], next: bytes[end...].first) {
                characters += 1
            }
        }
    }

    /// Most accented letters, punctuation and emoji in UTF-8 start with the bytes of Â Ã â ï or ð and a symbol.
    /// Windows-1252 text hardly ever has such a pair, so it is enough even if the rest of the character is bad.
    private static func startsWithMojibake(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let letter = bytes.first, let symbol = bytes.dropFirst().first else { return false }
        return [0xC2, 0xC3, 0xE2, 0xEF, 0xF0].contains(letter) && (0x80...0xBF).contains(symbol)
    }

    /// Some characters, such as ɔ, have the bytes of an accented letter and a symbol, such as É”. A symbol
    /// like that ends a word, so no letter comes next unless the symbol is a dash or an apostrophe.
    /// That sets É” apart from the œ in Bœuf, which would be BÅ“uf.
    private static func couldEndWindows1252Word(_ symbol: UInt8, next: UInt8?) -> Bool {
        let isDashOrApostrophe = [0x92, 0x96, 0x97, 0xAD].contains(symbol) // AD is the soft hyphen.
        guard let next, !isDashOrApostrophe else { return true }
        // From C0 on are the accented letters, which are also the bytes that start a character in UTF-8.
        let isLetter = next >= 0xC0 || (0x41...0x5A).contains(next) || (0x61...0x7A).contains(next)
        return !isLetter
    }

    /// Foundation's decoder rejects the whole file if it has one of the five bytes Windows-1252 leaves undefined.
    private static func decodeWindows1252(_ data: Data) -> String {
        var utf8: [UInt8] = []
        utf8.reserveCapacity(data.count)
        for byte in data {
            if byte < 0x80 { utf8.append(byte) } else { utf8 += windows1252[Int(byte) - 0x80] }
        }
        return String(decoding: utf8, as: UTF8.self)
    }

    /// The UTF-8 of the bytes from 80 on. The others are ASCII.
    private static let windows1252: [[UInt8]] = (0x80...UInt8.max).map { byte in
        Array((String(data: Data([byte]), encoding: .windowsCP1252) ?? "\u{FFFD}").utf8)
    }
}
