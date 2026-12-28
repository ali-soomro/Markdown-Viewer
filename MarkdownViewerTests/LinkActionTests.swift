import XCTest

final class LinkActionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("links \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = folder.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testWebAndMailLinksOpenOutside() throws {
        for address in ["https://example.com/a?b#c", "http://example.com", "HTTPS://example.com", "mailto:someone@example.com"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertEqual(LinkAction(for: url), .openOutside(url), address)
        }
    }

    func testOtherSchemesAreRefused() throws {
        for address in ["smb://host/share", "ssh://host", "ftp://host/x", "x-apple.systempreferences:x",
                        "shortcuts://run-shortcut?name=x", "javascript:1", "data:text/html,x", "data:image/png;base64,AA"] {
            XCTAssertEqual(LinkAction(for: try XCTUnwrap(URL(string: address))), .refuse, address)
        }
    }

    func testFilesTheAppReadsOpenHere() throws {
        // macOS takes files with exactly the last two names for plain text.
        for name in ["a.md", "b.markdown", "c.mdown", "d.mkd", "e.txt", "F.MD", "with space.md", "README", "LICENSE"] {
            let file = try makeFile(name)
            XCTAssertEqual(LinkAction(for: file), .openHere(file), name)
        }
    }

    func testOtherFilesAreOnlyShownInFinder() throws {
        for name in ["setup.command", "run.sh", "tool", "page.html", "paper.pdf", "x.terminal", "x.webloc"] {
            let file = try makeFile(name)
            XCTAssertEqual(LinkAction(for: file), .showInFinder(file), name)
        }
    }

    func testFoldersAreOnlyShownInFinderWhateverTheirName() throws {
        for name in ["Installer.app", "folder", "folder.md"] {
            let subfolder = folder.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
            guard case .showInFinder(let shown) = LinkAction(for: subfolder) else { XCTFail(name); continue }
            XCTAssertEqual(shown.path, subfolder.path)
        }
    }

    func testSymbolicLinksAreJudgedByWhatTheyLeadTo() throws {
        let script = try makeFile("setup.command")
        let notes = try makeFile("notes.md")
        XCTAssertEqual(LinkAction(for: try makeSymbolicLink("readme.md", to: script)), .showInFinder(script))
        XCTAssertEqual(LinkAction(for: try makeSymbolicLink("readme.command", to: notes)), .openHere(notes))
        let missing = folder.appendingPathComponent("missing.md")
        XCTAssertEqual(LinkAction(for: try makeSymbolicLink("broken.md", to: missing)), .refuse)
    }

    func testMissingFilesAreRefused() {
        XCTAssertEqual(LinkAction(for: folder.appendingPathComponent("missing.md")), .refuse)
    }

    func testAFileAddressCanBeWrittenInSeveralWays() throws {
        let file = try makeFile("a.md")
        for start in ["file://", "FILE://", "file:"] {
            XCTAssertEqual(LinkAction(for: try XCTUnwrap(URL(string: start + file.path(percentEncoded: true)))), .openHere(file), start)
        }
    }

    func testFilesOnOtherHostsAreRefused() throws {
        let path = try makeFile("a.md").path(percentEncoded: true)
        for host in ["server", "127.0.0.1", ":80", "user@"] {
            XCTAssertEqual(LinkAction(for: try XCTUnwrap(URL(string: "file://\(host)\(path)"))), .refuse, host)
        }
    }

    func testAFileAddressWithoutAWholePathIsRefused() throws {
        XCTAssertEqual(LinkAction(for: try XCTUnwrap(URL(string: "file:."))), .refuse)
    }

    func testEscapedSlashIsPartOfAName() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
        _ = try makeFile("docs/notes.md")
        let link = try XCTUnwrap(URL(string: folder.absoluteString + "docs%2Fnotes.md"))
        XCTAssertEqual(LinkAction(for: link), .refuse)
        let file = try makeFile("docs%2Fnotes.md")
        XCTAssertEqual(LinkAction(for: link), .openHere(file))
    }

    func testOnlyThePathOfAFileLinkCounts() throws {
        let file = try makeFile("a.md")
        let link = try XCTUnwrap(URL(string: file.absoluteString + "?plain=1#section"))
        XCTAssertEqual(LinkAction(for: link), .openHere(file))
    }

    private func makeFile(_ name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        return file
    }

    private func makeSymbolicLink(_ name: String, to target: URL) throws -> URL {
        let link = folder.appendingPathComponent(name)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        return link
    }
}
