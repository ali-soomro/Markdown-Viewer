import XCTest

/// Heading ids must be the ones GitHub generates, because tables of contents link to those.
@MainActor
final class HeadingIdTests: XCTestCase {
    func testIdsFollowGitHubsRules() async throws {
        let expected = [
            ("Plain heading", "plain-heading"),
            ("What's New?", "whats-new"),
            ("API & Usage", "api--usage"),
            ("Install 1.2.3 (beta)", "install-123-beta"),
            ("Step 1: Setup", "step-1-setup"),
            ("snake_case and kebab-case", "snake_case-and-kebab-case"),
            ("`code()` and **bold** [link](x.md)", "code-and-bold-link"),
            ("🚀 Launch", "-launch"),
            ("Über uns", "über-uns"),
            ("U\u{308}ber uns", "u\u{308}ber-uns"),
            ("日本語", "日本語"),
            ("हिन्दी", "हिन्दी"),
            ("E = mc²", "e--mc"),
            ("ΗΣ", "ησ"),
            ("ب\u{200C}ا", "ب\u{200C}ا"),
            ("Tom &amp; Jerry", "tom--jerry"),
        ]
        let ids = try await headingIds(in: expected.map { "## \($0.0)" })
        XCTAssertEqual(ids, expected.map(\.1))
        // Swift strings are equal if only the encoding of an accent differs, but a link would miss the heading.
        XCTAssertEqual(ids?.map { Array($0.utf8) }, expected.map { Array($0.1.utf8) })
    }

    func testRepeatedHeadingsGetNumberedIds() async throws {
        let ids = try await headingIds(in: ["# Fixed", "# Fixed!", "# Fixed 1", "# Fixed", "# constructor", "# constructor"])
        XCTAssertEqual(ids, ["fixed", "fixed-1", "fixed-1-1", "fixed-2", "constructor", "constructor-1"])
    }

    func testNumberingStartsAgainOnEveryRender() async throws {
        let page = PageHost(markdown: "# Same?\n\n# Same?")
        try await page.wait(until: "document.querySelectorAll('#content h1').length === 2")
        page.update(markdown: "# Same?\n\n# Same?\n\n# Same?")
        try await page.wait(until: "document.querySelectorAll('#content h1').length === 3")
        let ids = try await page.evaluate("Array.from(document.querySelectorAll('#content h1'), h => h.id)") as? [String]
        XCTAssertEqual(ids, ["same", "same-1", "same-2"])
    }

    private func headingIds(in blocks: [String]) async throws -> [String]? {
        let page = PageHost(markdown: blocks.joined(separator: "\n\n"))
        try await page.wait(until: "document.querySelectorAll('#content :is(h1, h2)').length === \(blocks.count)")
        return try await page.evaluate("Array.from(document.querySelectorAll('#content :is(h1, h2)'), h => h.id)") as? [String]
    }
}
