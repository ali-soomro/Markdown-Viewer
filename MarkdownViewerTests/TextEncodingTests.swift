import XCTest

/// The samples are read by reloading. Opening a file uses the same decoder and has a test of its own.
@MainActor
final class TextEncodingTests: XCTestCase {
    private let sample = "# Héading\n\n“one” — it’s €5 😀\n"

    func testOpeningAFile() throws {
        let samples = [try encoded(.utf8), Data([0xFF, 0xFE]) + (try encoded(.utf16LittleEndian)),
                       try XCTUnwrap("“CAFÉ” — €5".data(using: .windowsCP1252)), Data("Héllo ".utf8) + Data([0xFF])]
        let texts = [sample, sample, "“CAFÉ” — €5", "Héllo \u{FFFD}"]
        for (data, text) in zip(samples, texts) {
            let opened = try MarkdownDocument(file: FileWrapper(regularFileWithContents: data))
            XCTAssertEqual(Array(opened.text.unicodeScalars), Array(text.unicodeScalars))
        }
    }

    func testUTF8() throws {
        try check(Data(sample.utf8), reads: sample)
        try check(Data(), reads: "")
    }

    func testUTF8ByteOrderMarkIsNotPartOfTheText() throws {
        let mark = Data([0xEF, 0xBB, 0xBF])
        try check(mark + Data(sample.utf8), reads: sample)
        try check(mark + Data([0x61, 0xFF]), reads: "a\u{FFFD}")
    }

    func testUTF16WithByteOrderMark() throws {
        try check(Data([0xFF, 0xFE]) + encoded(.utf16LittleEndian), reads: sample)
        try check(Data([0xFE, 0xFF]) + encoded(.utf16BigEndian), reads: sample)
    }

    func testUTF32WithByteOrderMark() throws {
        try check(Data([0xFF, 0xFE, 0, 0]) + encoded(.utf32LittleEndian), reads: sample)
        try check(Data([0, 0, 0xFE, 0xFF]) + encoded(.utf32BigEndian), reads: sample)
    }

    func testUTF32CutInsideACharacterKeepsTheRest() throws {
        try check(Data([0, 0, 0xFE, 0xFF, 0, 0, 0, 0x41, 0, 0, 0]), reads: "A")
    }

    func testUTF16CutInsideACharacterKeepsTheRest() throws {
        let text = Data([0xFF, 0xFE, 0x23, 0, 0x20, 0, 0xE9, 0])
        // A last byte that is only half a code unit says nothing about the character.
        try check(text + Data([0x41]), reads: "# é")
        try check(text + Data([0x3D, 0xD8]), reads: "# é\u{FFFD}")
        try check(text + Data([0x3D, 0xD8, 0x00]), reads: "# é\u{FFFD}")
    }

    func testWindows1252() throws {
        let text = "# Héading\n\n“one” — it’s €5…\n"
        try check(XCTUnwrap(text.data(using: .windowsCP1252)), reads: text)
    }

    func testWindows1252LettersBeforePunctuationAreNotTakenForUTF8() throws {
        // These pairs and triples, such as C9 94 for É”, are also well-formed UTF-8.
        for text in ["“CAFÉ”", "“Spaß”", "„CAFÉ“", "“CAFÉ… É—”", "“café…”", "«\u{A0}CAFÉ\u{A0}»", "«\u{A0}thé\u{A0}»",
                     "»Spaß«", "»SMÅ« og »BLÅ«", "›Spaß‹", "# CAFÉ™ — menu", "NESTLÉ® — NESTLÉ® and NESTLÉ®",
                     "“CAFÉ’s” CAFÉ’s, CAFÉ’s", "CAFÉ—bar …", "CAFÉ–bar …", "PRÉ\u{AD}FACE…"] {
            try check(XCTUnwrap(text.data(using: .windowsCP1252)), reads: text)
        }
    }

    func testWindows1252EndingInAnAccentedLetter() throws {
        // At the end of the file, E9 and E9 85 also look like the start of a longer UTF-8 sequence.
        for text in ["un café", "un café…"] {
            try check(XCTUnwrap(text.data(using: .windowsCP1252)), reads: text)
        }
    }

    func testBytesWindows1252DoesNotDefineLeaveTheRestReadable() throws {
        try check(Data([0x93, 0x61, 0x94, 0x81, 0x8D, 0x8F, 0x90, 0x9D]),
                  reads: "“a”" + String(repeating: "\u{FFFD}", count: 5))
    }

    func testMoreBadPlacesThanUTF8CharactersMeansWindows1252() throws {
        try check(Data([0xE2, 0x80, 0xFF, 0x20, 0xFF]), reads: "â€ÿ ÿ")
    }

    func testOneBadByteInUTF8LeavesTheRestReadable() throws {
        try check(Data(sample.utf8) + Data([0xFF]) + Data("é".utf8), reads: sample + "\u{FFFD}é")
        try check(Data("café ".utf8) + Data([0xFF]), reads: "café \u{FFFD}")
        // One bad byte inside a character, here ” and 😀, can make all of its bytes bad.
        try check(Data("“it’s ".utf8) + Data([0xE2, 0xFF, 0x9D]), reads: "“it’s \u{FFFD}\u{FFFD}\u{FFFD}")
        try check(Data("Released ".utf8) + Data([0xF0, 0x80, 0x98, 0x80]),
                  reads: "Released " + String(repeating: "\u{FFFD}", count: 4))
        // “ without its last byte, between two other bad bytes.
        try check(Data([0xFF, 0xE2, 0x80, 0xFF]), reads: "\u{FFFD}\u{FFFD}\u{FFFD}")
    }

    func testDamagedUTF8KeepsLettersThatLookLikeWindows1252Punctuation() throws {
        // The second byte of œ, Ł and ś is a curly quote, an undefined byte and › in Windows-1252.
        for text in ["# Bœuf aux œufs ", "Łódź ", "Coś ważnego ", "Привет, мир ", "שלום ", "中文。", "→ next ", "90° ", "OK！ ", "😀 "] {
            try check(Data(text.utf8) + Data([0xFF]), reads: text + "\u{FFFD}")
        }
    }

    func testUTF8CutInsideACharacterKeepsTheRest() throws {
        try check(Data("# Héading “one”\n\nend é".utf8).dropLast(), reads: "# Héading “one”\n\nend \u{FFFD}")
        try check(Data("à la carte —".utf8).dropLast(), reads: "à la carte \u{FFFD}")
        // Nothing else in these files says that they are UTF-8.
        try check(Data("Released 😀".utf8).dropLast(), reads: "Released \u{FFFD}")
        try check(Data("Released —".utf8).dropLast(), reads: "Released \u{FFFD}")
        try check(Data("Released 😀".utf8).dropLast() + Data(" today".utf8), reads: "Released \u{FFFD} today")
    }

    func testReloadShowsADifferentSpellingOfTheSameCharacters() throws {
        // Swift strings compare these as equal, but as link targets they name different files.
        let document = MarkdownDocument()
        document.text = "[a](caf\u{E9}.md)"
        document.reload("[a](cafe\u{301}.md)")
        XCTAssertEqual(Array(document.text.unicodeScalars), Array("[a](cafe\u{301}.md)".unicodeScalars))
    }

    func testReloadOfUnchangedTextDoesNotPublish() throws {
        let document = MarkdownDocument()
        var updates = 0
        let subscription = document.objectWillChange.sink { updates += 1 }
        defer { subscription.cancel() }
        for _ in 1...2 {
            document.reload(sample)
            XCTAssertEqual(document.text, sample)
            XCTAssertEqual(updates, 1)
        }
    }

    private func encoded(_ encoding: String.Encoding) throws -> Data {
        try XCTUnwrap(sample.data(using: encoding))
    }

    /// Lets the watcher read a file with these bytes.
    private func check(_ data: Data, reads expected: String,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        let reloaded = MarkdownDocument()
        reloaded.text = "old text"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let watcher = FileWatcher()
        watcher.start(url: url, interval: 3600) { reloaded.reload($0) }
        for _ in 1...9 { watcher.check() } // An empty file is only shown after nine.
        let isReported = expectation(description: "The report is done")
        DispatchQueue.main.async { isReported.fulfill() }
        wait(for: [isReported], timeout: 20)
        XCTAssertEqual(Array(reloaded.text.unicodeScalars), Array(expected.unicodeScalars), file: file, line: line)
    }
}
