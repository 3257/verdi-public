import Foundation

/// How finding severities are named for a repository.
///
/// Findings are stored with the canonical `RecommendationSeverity` (critical, warning, suggestion,
/// nitpick) whatever the scheme, so old reviews, merging and insights keep working. The scheme only
/// decides which words the agents are asked to use, how those words parse back, what the UI shows
/// and what the posted comment says.
struct SeverityScheme: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        /// critical, warning, suggestion, nitpick
        case standard
        /// high, medium, low, the way GitHub Copilot labels its review comments
        case copilot
        /// Your own words per level; an empty word turns the level off
        case custom

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .standard: "Standard (critical, warning, suggestion, nitpick)"
            case .copilot: "Copilot style (high, medium, low)"
            case .custom: "Custom"
            }
        }
    }

    var kind: Kind
    /// Word per canonical level, keyed by `RecommendationSeverity.rawValue`; empty means unused
    var words: [String: String]

    static let standard = SeverityScheme(kind: .standard, words: [
        "critical": "critical", "warning": "warning", "suggestion": "suggestion", "nitpick": "nitpick"
    ])

    static let copilot = SeverityScheme(kind: .copilot, words: [
        "critical": "high", "warning": "medium", "suggestion": "low", "nitpick": ""
    ])

    /// A custom scheme starts from the standard words
    static func custom(_ words: [String: String]) -> SeverityScheme {
        SeverityScheme(kind: .custom, words: words)
    }

    /// Words other schemes use, accepted when parsing whatever the active scheme is
    private static let aliases: [String: RecommendationSeverity] = [
        "critical": .critical, "high": .critical, "blocker": .critical, "must": .critical,
        "warning": .warning, "medium": .warning, "should": .warning,
        "suggestion": .suggestion, "low": .suggestion, "minor": .suggestion, "could": .suggestion,
        "nitpick": .nitpick, "nit": .nitpick, "trivial": .nitpick
    ]

    // MARK: Levels and words

    /// Levels in use, most severe first
    var levels: [RecommendationSeverity] {
        RecommendationSeverity.allCases
            .sorted { $0.sortOrder < $1.sortOrder }
            .filter { !word(for: $0).isEmpty }
    }

    /// The word for a level, falling back to the canonical name so nothing ever shows blank
    func label(for severity: RecommendationSeverity) -> String {
        let word = self.word(for: severity)
        return word.isEmpty ? severity.rawValue : word
    }

    /// How a level is titled in the finding list's filter chips and section headers
    func heading(for severity: RecommendationSeverity) -> String {
        label(for: severity).capitalized
    }

    /// The raw configured word, possibly empty
    func word(for severity: RecommendationSeverity) -> String {
        words[severity.rawValue]?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// Maps a word an agent (or a stored review) used back to the canonical level: this scheme's
    /// words first, then the canonical names and other schemes' words
    func severity(forWord raw: String) -> RecommendationSeverity? {
        let word = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !word.isEmpty else { return nil }
        if let match = RecommendationSeverity.allCases.first(where: { self.word(for: $0).lowercased() == word }) { return match }
        return Self.aliases[word]
    }

    // MARK: Prompt text

    /// "high, medium, low" for the format instructions
    var promptWordList: String { levels.map { label(for: $0) }.joined(separator: ", ") }

    /// One sentence telling the agent which levels matter most, in its own words
    var prioritySentence: String {
        let used = levels
        guard used.count >= 2 else { return "" }
        let top = used.prefix(2).map { label(for: $0) }
        let rest = used.dropFirst(2).map { label(for: $0) }
        var sentence = "Prioritize \(top.joined(separator: " and ")) severity"
        if !rest.isEmpty { sentence += " over \(rest.joined(separator: " and "))" }
        return sentence + "."
    }

    /// For the repository rules editor. A rule that says "High" reached reviews as the critical
    /// level through the Copilot words; naming the mapping lets the author see that first.
    var rulesLegend: String {
        let pairs = levels.map { level -> String in
            let word = label(for: level)
            return word.lowercased() == level.rawValue ? word : "\(word) = \(level.rawValue)"
        }
        var text = "Severity words here: \(pairs.joined(separator: ", "))."
        if let high = severity(forWord: "high") {
            text += " A rule that asks for \"high\" files findings as \(high.rawValue)."
        }
        return text
    }

    /// Explains the levels to the agent when they differ from the canonical names
    var promptLegend: String {
        guard kind != .standard else { return "" }
        let meanings: [RecommendationSeverity: String] = [
            .critical: "must fix before merge: bugs, security, data loss",
            .warning: "should fix: likely defects, risky patterns",
            .suggestion: "improvement worth considering",
            .nitpick: "style and trivia"
        ]
        return levels.map { "\(label(for: $0)) = \(meanings[$0] ?? "")" }.joined(separator: "; ")
    }
}

// MARK: - Choosing the scheme

/// App-wide default scheme and the lookup a repository's setting overrides
enum SeveritySchemeSettings {
    private static let defaultKey = "review.severityScheme.default"

    /// Scheme used by repositories without their own choice (default: standard)
    static var appDefault: SeverityScheme {
        get {
            guard let data = UserDefaults.standard.data(forKey: defaultKey),
                  let scheme = try? JSONDecoder().decode(SeverityScheme.self, from: data) else { return .standard }
            return scheme
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: defaultKey) }
        }
    }

    /// The scheme for a repository: its own when set, else the app default
    @MainActor
    static func scheme(forRepoPath repoPath: String?) -> SeverityScheme {
        guard let repoPath,
              let repo = ConfigurationStore.shared.repositories.first(where: { $0.repoPath.lowercased() == repoPath.lowercased() }),
              let own = repo.severityScheme else { return appDefault }
        return own
    }
}
