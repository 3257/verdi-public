import Foundation

/// Strips personal data from anything that goes into the session log or a bug report:
/// home-directory paths, e-mail addresses, GitHub logins in URLs, and token-shaped strings.
/// Repository names and PR numbers stay: without them a report cannot be acted on.
enum LogRedactor {
    private static let personalPatterns: [(NSRegularExpression, String)] = [
        // /Users/<name>/… and /home/<name>/… → ~/…
        (try! NSRegularExpression(pattern: #"/(?:Users|home)/[^/\s'"]+"#), "~"),
        // e-mail addresses
        (try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#), "<email>")
    ]

    private static let secretPatterns: [(NSRegularExpression, String)] = [
        // GitHub and generic API tokens
        (try! NSRegularExpression(pattern: #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-ant-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,})\b"#), "<token>"),
        // OpenAI keys (`sk-…`, `sk-proj-…`). The digit keeps hyphenated names such as CSS classes.
        (try! NSRegularExpression(pattern: #"\bsk-(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}"#), "<token>"),
        // AWS access key ids
        (try! NSRegularExpression(pattern: #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#), "<token>"),
        // PEM private keys, with real or JSON-escaped line breaks. Only a closed block of key
        // text matches, so prose that names the markers keeps what stands between them.
        (try! NSRegularExpression(pattern: #"-----BEGIN [A-Z ]*PRIVATE KEY-----[A-Za-z0-9+/=\s\\:,-]*?-----END [A-Z ]*PRIVATE KEY-----"#), "<private key>"),
        // Authorization headers and token=… query parameters
        (try! NSRegularExpression(pattern: #"(?i)(authorization:\s*(?:bearer|token)\s+)\S+"#), "$1<token>"),
        (try! NSRegularExpression(pattern: #"(?i)([?&](?:token|access_token|api_key)=)[^&\s]+"#), "$1<token>"),
        // A bearer credential outside a header. The length and the digit keep prose and code
        // such as "Bearer authentication" or `Bearer \(token)`.
        (try! NSRegularExpression(pattern: #"\b((?i:bearer)\s+)(?=[A-Za-z0-9._~+/-]*[0-9])[A-Za-z0-9._~+/-]{20,}=*"#), "$1<token>")
    ]

    static func scrub(_ text: String) -> String {
        apply(personalPatterns + secretPatterns, to: text)
    }

    /// Scrubs each value of a context dictionary
    static func scrub(_ context: [String: String]) -> [String: String] {
        context.mapValues(scrub)
    }

    /// Masks token-shaped strings only, for review text kept on disk. Review text is mostly code,
    /// which the log rules would change: `git@github.com:o/r.git` would become `<email>:o/r.git`.
    static func maskSecrets(_ text: String) -> String {
        apply(secretPatterns, to: text)
    }

    /// Text posted to GitHub: tokens masked and this Mac's home folder shortened to `~`, so a
    /// review that names a local worktree does not publish the account name. Every other path
    /// and address is the PR's own code and is posted unchanged.
    static func scrubForPosting(_ text: String, homeDirectory: String = NSHomeDirectory()) -> String {
        var result = maskSecrets(text)
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        guard home.count > 1,
              let regex = try? NSRegularExpression(
                  pattern: NSRegularExpression.escapedPattern(for: home) + #"(?![A-Za-z0-9._-])"#
              ) else { return result }
        result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                withTemplate: "~")
        return result
    }

    private static func apply(_ patterns: [(NSRegularExpression, String)], to text: String) -> String {
        var result = text
        for (regex, replacement) in patterns {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                    withTemplate: replacement)
        }
        return result
    }
}
