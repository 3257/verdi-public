import Foundation

/// Finds every GitHub pull request named in copied text, wherever it sits: a bullet list copied
/// from Slack or a browser keeps its titles in the plain text and its links only in the HTML,
/// so each copied flavour is searched, not just what a text field would receive.
///
/// A PR is found as a URL anywhere in the text (an `href`, a bare link, Slack's `<url|text>`,
/// a tab path such as `/files` or `#discussion` after the number, or percent-encoded inside a
/// redirect link), or, in plain text only, as `owner/repo#123`. Issues, commits and PR lists
/// are not PRs. Each PR is returned once, in the order it first appears.
enum PullRequestLinkExtractor {
    private static let name = "[A-Za-z0-9_.-]+"

    /// `github.com/owner/repo/pull/123`, not as the tail of another host name
    private static let urlPattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9.-])(?:www\.)?github\.com/(\#(name))/(\#(name))/pull/(\d+)(?!\d)"#,
        options: .caseInsensitive
    )

    /// `owner/repo#123` standing on its own, so a URL path or file path is not read as one
    private static let shortPattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./#-])(\#(name))/(\#(name))#(\d+)(?![\d\w])"#
    )

    /// Pull request URLs on any host, to count the ones `links` ignores
    private static let anyHostPattern = try! NSRegularExpression(
        pattern: #"https?://([A-Za-z0-9.-]+)/\#(name)/\#(name)/pull/\d+(?!\d)"#,
        options: .caseInsensitive
    )

    /// Pull request links on a host other than github.com, each counted once. Verdi reviews
    /// github.com only; without this count the sheet said "8 found" for 10 copied links.
    static func otherHostLinkCount(richTexts: [String] = [], plainTexts: [String] = []) -> Int {
        var seen = Set<String>()
        for text in richTexts + plainTexts {
            for variant in variants(of: text) {
                let range = NSRange(variant.startIndex..., in: variant)
                for match in anyHostPattern.matches(in: variant, range: range) {
                    guard let host = Range(match.range(at: 1), in: variant),
                          let whole = Range(match.range, in: variant) else { continue }
                    let name = variant[host].lowercased()
                    guard name != "github.com", name != "www.github.com" else { continue }
                    seen.insert(variant[whole].lowercased())
                }
            }
        }
        return seen.count
    }

    /// - Parameters:
    ///   - richTexts: HTML and other markup, searched for URLs only
    ///   - plainTexts: plain text, searched for URLs and for `owner/repo#123`
    static func links(richTexts: [String] = [], plainTexts: [String] = []) -> [PullRequestLink] {
        var seen = Set<String>()
        var result: [PullRequestLink] = []
        func add(_ found: [PullRequestLink]) {
            for link in found where seen.insert(link.identity).inserted { result.append(link) }
        }
        for text in richTexts {
            for variant in variants(of: text) { add(matches(urlPattern, in: variant)) }
        }
        for text in plainTexts {
            for variant in variants(of: text) { add(matches(urlPattern, in: variant)) }
            add(matches(shortPattern, in: text))
        }
        return result
    }

    /// The text as copied, with HTML's escaped slashes and ampersands written out, and with
    /// percent-encoding removed, which is how a redirect link carries its target
    private static func variants(of text: String) -> [String] {
        let unescaped = text
            .replacing("&#x2F;", with: "/").replacing("&#x2f;", with: "/").replacing("&#47;", with: "/")
            .replacing("&sol;", with: "/").replacing("&amp;", with: "&")
        var variants = [unescaped]
        if let decoded = unescaped.removingPercentEncoding, decoded != unescaped { variants.append(decoded) }
        return variants
    }

    private static func matches(_ expression: NSRegularExpression, in text: String) -> [PullRequestLink] {
        expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let owner = Range(match.range(at: 1), in: text),
                  let repo = Range(match.range(at: 2), in: text),
                  let number = Range(match.range(at: 3), in: text) else { return nil }
            return PullRequestLink(owner: String(text[owner]), repo: String(text[repo]), number: String(text[number]))
        }
    }
}
