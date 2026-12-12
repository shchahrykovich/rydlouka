#if canImport(Darwin)
import Foundation
import Testing
@testable import agtermCore

struct ChatMarkdownTests {
    private func plain(_ text: AttributedString) -> String { String(text.characters) }

    private func outline(_ blocks: [ChatMarkdown.Block]) -> [String] {
        blocks.map { block in
            switch block {
            case .text(let text): "text \(plain(text))"
            case .heading(let text, let level): "h\(level) \(plain(text))"
            case .code(let code): "code \(code)"
            case .table(let table): "table \(table.header.map(plain)) \(table.rows.map { $0.map(plain) })"
            case .list(let items): "list \(items.map { "\($0.marker) \(outline($0.blocks))" })"
            case .quote(let blocks): "quote \(outline(blocks))"
            case .rule: "rule"
            }
        }
    }

    @Test func aReportHasItsHeadingTableAndText() {
        let report = "### Deal check\n\n| Check | Result |\n|---|---|\n| Chrome | YES |\n\nThis is a test."
        #expect(outline(ChatMarkdown.blocks(of: report))
            == ["h3 Deal check", #"table ["Check", "Result"] [["Chrome", "YES"]]"#, "text This is a test."])
    }

    @Test func plainTextKeepsItsLinesAndStaysOneText() {
        #expect(outline(ChatMarkdown.blocks(of: "one\ntwo\n\nthree")) == ["text one\ntwo\n\nthree"])
        #expect(outline(ChatMarkdown.blocks(of: "")).isEmpty)
    }

    @Test func emptyCellsKeepTheirColumns() throws {
        let blocks = ChatMarkdown.blocks(of: "| a | b | c |\n|:--|:-:|--:|\n| | 2 | |\n| | | |\n| 1 | | 3 |")
        guard case .table(let table) = try #require(blocks.first) else { return #expect(Bool(false)) }
        #expect(table.rows.map { $0.map(plain) } == [["", "2", ""], ["", "", ""], ["1", "", "3"]])
        #expect(table.columns == [.left, .center, .right])
    }

    @Test(arguments: [([50, 400, 60], 600, [50, 400, 60]), ([50, 900, 60], 600, [50, 490, 60]), ([50, 900, 800], 600, [50, 275, 275]),
                      ([], 600, [])] as [([Double], Double, [Double])])
    func onlyTheWidestColumnsGiveWay(ideal: [Double], width: Double, expected: [Double]) {
        #expect(ChatMarkdown.Table.widths(ideal, in: width) == expected)
    }

    @Test func listsNestAndKeepTheirNumbers() {
        #expect(outline(ChatMarkdown.blocks(of: "3. a\n4. b\n   - c\n\nend"))
            == [#"list ["3. [\"text a\"]", "4. [\"text b\", \"list [\\\"• [\\\\\\\"text c\\\\\\\"]\\\"]\"]"]"#, "text end"])
    }

    @Test func codeKeepsItsSpacesAndItsMarks() {
        #expect(outline(ChatMarkdown.blocks(of: "```sh\nif x\n  **y**\n\nfi\n```")) == ["code if x\n  **y**\n\nfi"])
    }

    @Test func aQuoteHoldsBlocksAndARuleStandsAlone() {
        #expect(outline(ChatMarkdown.blocks(of: "> # a\n> b\n\n---\n\nc")) == [#"quote ["h1 a", "text b"]"#, "rule", "text c"])
    }

    @Test func rawHTMLIsShownAsItWasWritten() {
        #expect(outline(ChatMarkdown.blocks(of: "<div>\nhi\n</div>")) == ["text <div>\nhi\n</div>"])
    }

    @Test func aLineKeepsItsStylesAndLinks() throws {
        let blocks = ChatMarkdown.blocks(of: "**b** `c` [d](https://e.test)")
        guard case .text(let text) = try #require(blocks.first) else { return #expect(Bool(false)) }
        #expect(text.runs.compactMap(\.inlinePresentationIntent) == [.stronglyEmphasized, .code])
        #expect(text.runs.compactMap(\.link) == [URL(string: "https://e.test")])
        #expect(text.runs.allSatisfy { $0.presentationIntent == nil })
    }

    @Test func aClickOpensOnlyWebMailAndViewerLinks() throws {
        let opens = ["https://e.test", "http://e.test", "mailto:a@e.test", "vibeviewer://open?path=/a.md", "HTTPS://e.test"]
        let refused = ["file:///Applications/Calculator.app", "/tmp/run.command", "x-apple.systempreferences:", "ssh://e.test", "javascript:alert(1)"]
        for text in opens { #expect(ChatMarkdown.opensOnClick(try #require(URL(string: text))), "\(text)") }
        for text in refused { #expect(!ChatMarkdown.opensOnClick(try #require(URL(string: text))), "\(text)") }
    }
}
#endif
