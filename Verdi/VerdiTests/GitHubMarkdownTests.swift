import Foundation
import Testing
@testable import Verdi

@Suite("GitHub markdown")
struct GitHubMarkdownTests {

    @Test("A details block becomes its summary in bold, and its content stays")
    func detailsBlock() {
        let body = """
        Header line

        <details>
        <summary>Pull request overview</summary>

        Adds coverage for opening cards.
        </details>
        """

        let text = GitHubMarkdown.sanitize(body)

        #expect(text.contains("**Pull request overview**"))
        #expect(text.contains("Adds coverage for opening cards."))
        #expect(!text.contains("<details>"))
        #expect(!text.contains("</details>"))
        #expect(!text.contains("<summary>"))
    }

    @Test("Task lists read as checkboxes and keep their bullet")
    func taskList() {
        let text = GitHubMarkdown.sanitize("- [x] Complies with the guidelines\n- [ ] Not done\n- Plain item")

        #expect(text.contains("- ☑︎ Complies with the guidelines"))
        #expect(text.contains("- ☐ Not done"))
        #expect(text.contains("- Plain item"))
    }

    @Test("Hidden bot markers and line breaks go")
    func commentsAndBreaks() {
        let text = GitHubMarkdown.sanitize("Visible<!-- hidden state -->\nOne<br>Two")

        #expect(!text.contains("hidden state"))
        #expect(text.contains("Visible"))
        #expect(text.contains("One\nTwo"))
    }

    @Test("A bot's severity badge becomes its alt text, and the link after it stays")
    func pictureBadge() {
        let badge = #"<picture><source media="(prefers-color-scheme: dark)" srcset="d.svg">"#
            + #"<source media="(prefers-color-scheme: light)" srcset="l.svg">"#
            + #"<img src="l.png" alt="Medium severity" width="62" height="18" align="texttop"></picture>"#
        let text = GitHubMarkdown.sanitize("- \(badge) [Cover the fixture path](https://github.example/r/1) · New")

        #expect(text == "- **Medium severity** [Cover the fixture path](https://github.example/r/1) · New")
    }

    @Test("An image without alt text goes, and alt text is decoded")
    func plainImages() {
        let text = GitHubMarkdown.sanitize(#"Before <img src="a.png"> after <IMG alt='Tom &amp; Jerry' src="b.png" />"#)

        #expect(text == "Before  after **Tom & Jerry**")
    }

    @Test("Inline code HTML becomes Markdown")
    func inlineCode() {
        let text = GitHubMarkdown.sanitize("Use <code>value</code> here")

        #expect(text == "Use `value` here")
    }

    @Test("Bot HTML anchors become clickable Markdown without leaking attributes")
    func inlineLinks() {
        let body = #"💡 <a href="/owner/repo/new/main?name=a&amp;b" class="Link--inTextBlock" target="_blank">Add a <strong>review</strong> skill</a> or <a href='https://docs.example/path'>learn more</a>."#
        let text = GitHubMarkdown.sanitize(body)

        #expect(text.contains("[Add a review skill](/owner/repo/new/main?name=a&b)"))
        #expect(text.contains("[learn more](https://docs.example/path)"))
        #expect(!text.contains("<a") && !text.contains("class=") && !text.contains("target="))
    }

    @Test("Dropped tags leave no hole of blank lines")
    func blankRuns() {
        let text = GitHubMarkdown.sanitize("First\n\n<div>\n\n\n</div>\n\nLast")

        #expect(!text.contains("\n\n\n"))
        #expect(text.hasPrefix("First"))
        #expect(text.hasSuffix("Last"))
    }

    @Test("Markdown with nothing to strip is unchanged")
    func plainMarkdown() {
        let body = "## Heading\n\nA paragraph with `code`.\n\n- One\n- Two"

        #expect(GitHubMarkdown.sanitize(body) == body)
    }
}
