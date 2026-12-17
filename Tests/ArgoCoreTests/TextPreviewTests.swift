import Foundation
import Testing
@testable import ArgoCore

/// Slack markup to what a row shows (docs/Slack through the gateway.md "Message markup").
@Suite struct TextPreviewTests {
    typealias Run = MessagePreview.Run

    @Test func mentionsNamesAndLinksResolve() {
        let p = TextPreview.parse("<@U1|Ada Quill> see <#C1|backend> and <https://example.com/x|the doc>, <!subteam^S1|@ops-team> <!here>")
        #expect(p.runs == [.mention("@Ada Quill"), .plain(" see #backend and the doc, "), .mention("@ops-team"),
                           .plain(" "), .mention("@here")])
    }

    @Test func missingLabelsFallBack() {
        let p = TextPreview.parse("<@U1> <#C1> <!subteam^S1> <https://example.com>")
        #expect(p.runs == [.mention("@someone"), .plain(" #channel "), .mention("@group"), .plain(" https://example.com")])
    }

    @Test func aDateShowsItsFallbackPlain() {
        let p = TextPreview.parse("Due <!date^1700000000^{date_short}|Dec 1> at noon")
        #expect(p.runs == [.plain("Due Dec 1 at noon")])
    }

    /// Asterisks in inline code or a link label are text; bold around a mention still goes.
    @Test func boldMarkersSkipCodeAndTokens() {
        #expect(TextPreview.parse("run `rm *.tmp *.log` now").runs == [.plain("run "), .code("rm *.tmp *.log"), .plain(" now")])
        #expect(TextPreview.parse("see <https://example.com|*a* and *b*>").runs == [.plain("see *a* and *b*")])
        #expect(TextPreview.parse("*ping <@U1|Ada>* please").runs == [.plain("ping "), .mention("@Ada"), .plain(" please")])
    }

    @Test func anEmailIsNotAMention() {
        let p = TextPreview.parse("Write to ana@corp.example, cc @sam")
        #expect(p.runs == [.plain("Write to ana@corp.example, cc "), .mention("@sam")])
    }

    @Test func entitiesDecode() {
        let p = TextPreview.parse("&quot;a&quot; &amp; it&#39;s &lt;b&gt; &amp;lt;")
        #expect(p.text == "\"a\" & it's <b> &lt;")
        // An escaped token is text, not a resolved name.
        #expect(TextPreview.parse("&lt;#C1|x&gt;").runs == [.plain("<#C1|x>")])
    }

    @Test func privateUseCharactersRenderWhole() {
        let raw = "a\u{E000}b <@U1|Ada> c\u{E001}d \u{E000}"
        let p = TextPreview.parse(raw)
        #expect(p.runs == [.plain("a\u{E000}b "), .mention("@Ada"), .plain(" c\u{E001}d \u{E000}")])
    }

    @Test func boldIsStrippedAndWhitespaceCollapsed() {
        let p = TextPreview.parse("  *Heads up*:\n\n  the   *build* is red  ")
        #expect(p.runs == [.plain("Heads up: the build is red")])
        #expect(TextPreview.parse("*<@U1|Ada>* hi").runs == [.mention("@Ada"), .plain(" hi")])
    }

    @Test func codeBlockBecomesTheSnippet() {
        let p = TextPreview.parse("look:\n```\tlet x = 1\nlet y = &lt;2&gt;\n```\nand ```second```")
        #expect(p.snippet == "    let x = 1\nlet y = <2>")
        #expect(p.runs == [.plain("look: and")])
        #expect(TextPreview.parse("```\n```").snippet == nil)
    }

    @Test func inlineCodeIsMono() {
        let p = TextPreview.parse("run `make <@U1|x>` now")
        #expect(p.runs == [.plain("run "), .code("make @x"), .plain(" now")])
    }

    @Test func emptyTextHasNoRuns() {
        #expect(TextPreview.parse("").isEmpty)
        #expect(TextPreview.parse("  \n ").isEmpty)
        #expect(TextPreview.parse("```only code```").isEmpty)
    }

    @Test func aGroupRowWithAnEmptyPreviewHasNoNamePrefix() {
        let members = [("U2", "Ines Bauer"), ("U3", "Tomás Ferreira")]
        let empty = DisplayRow.build([dm(1, channel: "G1", author: "U2", name: "Ines Bauer", group: members)])[0]
        #expect(RowLabels.previewPrefix(empty, preview: TextPreview.parse("")) == nil)
        #expect(RowLabels.previewPrefix(empty, preview: TextPreview.parse("hi")) == "Ines: ")
        let single = DisplayRow.build([dm(1)])[0]
        #expect(RowLabels.previewPrefix(single, preview: TextPreview.parse("hi")) == nil)
    }

    @Test func theCacheParsesEachMessageOnce() {
        let rows = DisplayRow.build([item(1), item(2), dm(3)])
        var cache = PreviewCache()
        cache.update(rows)
        #expect(cache.parseCount == 3)
        // Drawing rows again, or a new snapshot with the same messages, parses nothing.
        for row in rows { _ = cache.preview(for: row.last) }
        cache.update(rows)
        #expect(cache.parseCount == 3)
        // A new message in the conversation is parsed; the one it replaced is forgotten.
        let more = DisplayRow.build([item(1), item(2), dm(3), dm(4)])
        cache.update(more)
        #expect(cache.parseCount == 4)
        cache.update(rows)
        #expect(cache.parseCount == 5)
    }

    @Test func labels() {
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(RowLabels.age(now.addingTimeInterval(-30), now: now) == "now")
        #expect(RowLabels.age(now.addingTimeInterval(-14 * 60), now: now) == "14m")
        #expect(RowLabels.age(now.addingTimeInterval(-72 * 60), now: now) == "1h 12m")
        #expect(RowLabels.age(now.addingTimeInterval(-1441 * 60), now: now) == "1d 0h")
        #expect(RowLabels.initials("Ada Quill Vane") == "AQ")
        let group = DisplayRow.build([dm(1, channel: "G1", group: [("U2", "Lars Vane"), ("U3", "Ines Bauer")])])[0]
        #expect(RowLabels.name(group) == "Lars, Ines")
        #expect(RowLabels.code(group.kind) == "DM")
    }
}
