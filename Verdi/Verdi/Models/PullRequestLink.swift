import Foundation

/// A GitHub pull request named by pasted text: a PR URL, with or without its scheme and with any
/// tab path after the number, or the short `owner/repo#123` form.
struct PullRequestLink: Equatable {
    let repoPath: String
    let number: String
    let url: URL

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = "[A-Za-z0-9_.-]+"
        let patterns = [
            #"^(?:https?://)?(?:www\.)?github\.com/(\#(name))/(\#(name))/pull/(\d+)(?:[/?#].*)?$"#,
            #"^(\#(name))/(\#(name))#(\d+)$"#
        ]
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = expression.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let owner = Range(match.range(at: 1), in: trimmed),
                  let repo = Range(match.range(at: 2), in: trimmed),
                  let number = Range(match.range(at: 3), in: trimmed),
                  let url = URL(string: "https://github.com/\(trimmed[owner])/\(trimmed[repo])/pull/\(trimmed[number])")
            else { continue }
            repoPath = "\(trimmed[owner])/\(trimmed[repo])"
            self.number = String(trimmed[number])
            self.url = url
            return
        }
        return nil
    }

    /// A link found inside longer text, already split into its parts
    init?(owner: String, repo: String, number: String) {
        guard let url = URL(string: "https://github.com/\(owner)/\(repo)/pull/\(number)") else { return nil }
        repoPath = "\(owner)/\(repo)"
        self.number = number
        self.url = url
    }

    /// GitHub ignores case in owner and repository names, so two spellings are one PR
    var identity: String { "\(repoPath.lowercased())#\(number)" }
}
