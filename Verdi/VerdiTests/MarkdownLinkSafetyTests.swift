import Foundation
import Testing
@testable import Verdi

@Suite("Markdown link safety")
struct MarkdownLinkSafetyTests {
    private func links(in markdown: String) -> [URL] {
        MarkdownInlineText.attributed(markdown).runs.compactMap(\.link)
    }

    @Test("Untrusted prose keeps web links and drops links that open files, shares or apps",
          arguments: [
              "file:///Applications/Calculator.app",
              "smb://attacker.example/share",
              "javascript:alert(1)",
              "x-apple-systempreferences:com.apple.preference.security",
              "vscode://file/etc/passwd"
          ])
    func dropsUnsafeSchemes(_ target: String) {
        let markdown = "[Fix docs](\(target)) and <\(target)>"
        #expect(links(in: markdown).isEmpty)
        #expect(String(MarkdownInlineText.attributed(markdown).characters).contains("Fix docs"),
                "The label stays readable without the link")
    }

    @Test("Web links and file references into the diff still work")
    func keepsWebAndDiffLinks() {
        #expect(links(in: "[PR](https://github.com/o/r/pull/1) and [docs](http://example.com)").count == 2)
        let reference = links(in: "See `Sources/App.swift:12`")
        #expect(reference.count == 1)
        #expect(reference.first?.scheme == ReviewFileReference.scheme)
    }
}
