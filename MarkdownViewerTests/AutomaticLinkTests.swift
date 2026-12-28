import XCTest

/// Web addresses in plain text become links; file names do not, even if they end like a web domain.
@MainActor
final class AutomaticLinkTests: XCTestCase {
    func testFileNamesAreNotLinks() async throws {
        let links = try await linkTargets(in: """
            See README.md, CHANGELOG.md, setup.py, install.sh and **main.rs**. Run cmd.sh:12 or //tools.pl

            - a.pl
            - docs/setup.md
            """)
        XCTAssertEqual(links, [])
    }

    func testDomainsAreLinksOnlyWithWwwOrAScheme() async throws {
        let links = try await linkTargets(in: "example.com, example.com/a, www.example.com and https://example.com")
        XCTAssertEqual(links, ["http://www.example.com", "https://example.com"])
    }

    func testWebAddressesAreStillLinks() async throws {
        let links = try await linkTargets(in: """
            README.md, https://example.com/README.md, http://localhost:8080/a and joe@example.com.

            www.example.com, (www.example.com/a_(b)?q=1) and WWW.Example.org:80/x.

            [README.md](README.md)
            """)
        XCTAssertEqual(links, [
            "https://example.com/README.md", "http://localhost:8080/a", "mailto:joe@example.com",
            "http://www.example.com", "http://www.example.com/a_(b)?q=1", "http://WWW.Example.org:80/x",
            "README.md",
        ])
    }

    func testWwwInsideAPathOrAnEmailAddressIsNotAWebAddress() async throws {
        let links = try await linkTargets(in: "index.sh/www.example.com, sites/www.example.com/index.html and joe@www.example.com")
        XCTAssertEqual(links, ["mailto:joe@www.example.com"])
    }

    func testAFileNameDoesNotHideTheAddressAfterIt() async throws {
        let links = try await linkTargets(in: "README.md,www.example.com and setup.py (joe@example.com)")
        XCTAssertEqual(links, ["http://www.example.com", "mailto:joe@example.com"])
    }

    func testALongAddressIsKeptWhole() async throws {
        let address = "www.example.com/?q=" + String(repeating: "a", count: 3000) + ",b,joe@example.com"
        let links = try await linkTargets(in: "README.md " + address)
        XCTAssertEqual(links, ["http://" + address])
    }

    private func linkTargets(in markdown: String) async throws -> [String]? {
        let page = PageHost(markdown: markdown)
        try await page.wait(until: "document.querySelector('#content p')")
        return try await page.evaluate("Array.from(document.querySelectorAll('#content a'), a => a.getAttribute('href'))") as? [String]
    }
}
