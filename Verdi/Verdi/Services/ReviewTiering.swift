import Foundation

// MARK: - Tiers

/// Review depth chosen from the PR's size, in the spirit of Copilot's review levels
enum ReviewTier: String, Codable, CaseIterable, Sendable {
    /// One agent, small budget: a fast sanity pass
    case quick
    /// One agent covering every enabled area, one pass per area
    case standard
    /// Two agents: a deep group on the default model and a light group on a cheaper one
    case large
    /// One agent per enabled area, the widest fan-out
    case extraLarge

    var displayName: String {
        switch self {
        case .quick: "Quick"
        case .standard: "Standard"
        case .large: "Large"
        case .extraLarge: "Extra large"
        }
    }

    /// Tool calls each agent is asked to stay within, from the saved thresholds
    var toolBudget: Int { ReviewTierSettings.thresholds.budget(for: self) }

    /// Whether the tier fans out to more than one agent
    var isParallel: Bool {
        switch self {
        case .quick, .standard: false
        case .large, .extraLarge: true
        }
    }
}

// MARK: - Thresholds

/// Boundaries between tiers. Lines are additions plus deletions; files trip the next tier up
/// even when the line count does not, because spread costs more verification than volume.
struct ReviewTierThresholds: Codable, Equatable, Sendable {
    var quickMaxLines = 150
    var quickMaxFiles = 5
    var standardMaxLines = 500
    var largeMaxLines = 1200
    /// More files than this bumps Standard to Large
    var largeMinFiles = 16
    /// More files than this bumps Large to Extra large
    var extraLargeMinFiles = 31
    /// Above this the app asks before reviewing; the team splits PRs past this point
    var confirmAboveLines = 2000
    /// Tool calls each agent is asked to stay within, per tier
    var quickBudget = 4
    var standardBudget = 10
    var largeBudget = 10
    var extraLargeBudget = 12

    static let `default` = ReviewTierThresholds()

    func budget(for tier: ReviewTier) -> Int {
        switch tier {
        case .quick: quickBudget
        case .standard: standardBudget
        case .large: largeBudget
        case .extraLarge: extraLargeBudget
        }
    }

    // Older saved thresholds lack the budget keys; fall back to the defaults for those
    private enum CodingKeys: String, CodingKey {
        case quickMaxLines, quickMaxFiles, standardMaxLines, largeMaxLines, largeMinFiles, extraLargeMinFiles, confirmAboveLines
        case quickBudget, standardBudget, largeBudget, extraLargeBudget
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReviewTierThresholds()
        quickMaxLines = try c.decodeIfPresent(Int.self, forKey: .quickMaxLines) ?? d.quickMaxLines
        quickMaxFiles = try c.decodeIfPresent(Int.self, forKey: .quickMaxFiles) ?? d.quickMaxFiles
        standardMaxLines = try c.decodeIfPresent(Int.self, forKey: .standardMaxLines) ?? d.standardMaxLines
        largeMaxLines = try c.decodeIfPresent(Int.self, forKey: .largeMaxLines) ?? d.largeMaxLines
        largeMinFiles = try c.decodeIfPresent(Int.self, forKey: .largeMinFiles) ?? d.largeMinFiles
        extraLargeMinFiles = try c.decodeIfPresent(Int.self, forKey: .extraLargeMinFiles) ?? d.extraLargeMinFiles
        confirmAboveLines = try c.decodeIfPresent(Int.self, forKey: .confirmAboveLines) ?? d.confirmAboveLines
        quickBudget = try c.decodeIfPresent(Int.self, forKey: .quickBudget) ?? d.quickBudget
        standardBudget = try c.decodeIfPresent(Int.self, forKey: .standardBudget) ?? d.standardBudget
        largeBudget = try c.decodeIfPresent(Int.self, forKey: .largeBudget) ?? d.largeBudget
        extraLargeBudget = try c.decodeIfPresent(Int.self, forKey: .extraLargeBudget) ?? d.extraLargeBudget
        self = sanitized()
    }

    /// The ranges Settings offers. A saved 0 in the confirmation line made every review ask first
    /// and every batch review skip, so decoded and typed values are clamped to these.
    enum Limits {
        static let quickMaxLines = 20...1000
        static let quickMaxFiles = 1...50
        static let standardMaxLines = 50...3000
        static let largeMaxLines = 100...5000
        static let largeMinFiles = 2...200
        static let extraLargeMinFiles = 2...500
        static let confirmAboveLines = 200...20000
        static let budget = 1...50
    }

    /// Every value clamped to `Limits`, with each tier's line and file bounds no smaller than the
    /// tier before it
    func sanitized() -> ReviewTierThresholds {
        func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(value, range.lowerBound), range.upperBound)
        }
        var result = self
        result.quickMaxLines = clamp(quickMaxLines, Limits.quickMaxLines)
        result.quickMaxFiles = clamp(quickMaxFiles, Limits.quickMaxFiles)
        result.standardMaxLines = max(clamp(standardMaxLines, Limits.standardMaxLines), result.quickMaxLines)
        result.largeMaxLines = max(clamp(largeMaxLines, Limits.largeMaxLines), result.standardMaxLines)
        result.largeMinFiles = clamp(largeMinFiles, Limits.largeMinFiles)
        result.extraLargeMinFiles = max(clamp(extraLargeMinFiles, Limits.extraLargeMinFiles), result.largeMinFiles)
        result.confirmAboveLines = clamp(confirmAboveLines, Limits.confirmAboveLines)
        result.quickBudget = clamp(quickBudget, Limits.budget)
        result.standardBudget = clamp(standardBudget, Limits.budget)
        result.largeBudget = clamp(largeBudget, Limits.budget)
        result.extraLargeBudget = clamp(extraLargeBudget, Limits.budget)
        return result
    }
}

/// Persisted thresholds
enum ReviewTierSettings {
    private static let key = "review.tiers.thresholds"

    static var thresholds: ReviewTierThresholds {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let decoded = try? JSONDecoder().decode(ReviewTierThresholds.self, from: data) else {
                return .default
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - Agent Groups

/// One parallel agent and the focus areas it covers. The lead area gives the agent its
/// identity in the UI (chip, colour) and its model setting.
struct ReviewAgentGroup: Identifiable, Equatable, Sendable {
    let lead: ReviewFocusArea
    let areas: [ReviewFocusArea]
    /// Model alias for the CLI, empty to inherit its default
    let model: String

    var id: String { lead.rawValue }

    /// "Bugs & Logic" or "Bugs & Logic · Security · Error Handling"
    var displayName: String {
        areas.map(\.displayName).joined(separator: " · ")
    }
}

// MARK: - Plan

/// What a review will run: the tier, its agents (empty for a single pass) and the budget
struct ReviewPlan: Equatable, Sendable {
    let tier: ReviewTier
    let groups: [ReviewAgentGroup]
    let toolBudget: Int
    let changedLines: Int?
    let changedFiles: Int

    var agentCount: Int { max(groups.count, 1) }

    /// One line for the review log, e.g. "Medium plan: 312 lines, 7 files → 1 agent, budget 8 tool calls"
    var summary: String {
        let lines = changedLines.map { "\($0) lines" } ?? "size unknown"
        return "\(tier.displayName) plan: \(lines), \(changedFiles) file\(changedFiles == 1 ? "" : "s") → " +
            "\(agentCount) agent\(agentCount == 1 ? "" : "s"), budget \(toolBudget) tool calls each"
    }
}

// MARK: - Tiering

enum ReviewTiering {
    /// Areas whose findings need reasoning; they stay together on the stronger model
    static let deepAreas: [ReviewFocusArea] = [.bugs, .security, .errorHandling, .performance]
    /// Pattern-matching areas that a cheaper model handles well
    static let lightAreas: [ReviewFocusArea] = [.style, .testing, .documentation, .simplification]

    /// Tier from size alone
    static func tier(lines: Int?, files: Int, thresholds: ReviewTierThresholds = ReviewTierSettings.thresholds) -> ReviewTier {
        // Unknown size: assume medium rather than fanning out blindly
        guard let lines else { return files >= thresholds.extraLargeMinFiles ? .extraLarge : .standard }
        if files >= thresholds.extraLargeMinFiles || lines > thresholds.largeMaxLines { return .extraLarge }
        if files >= thresholds.largeMinFiles || lines > thresholds.standardMaxLines { return .large }
        if lines <= thresholds.quickMaxLines && files <= thresholds.quickMaxFiles { return .quick }
        return .standard
    }

    /// Tier honouring the preset's strategy. The fixed strategies keep a selected review level
    /// from silently multiplying agents when the PR crosses a size threshold.
    static func tier(
        strategy: ReviewStrategy,
        lines: Int?,
        files: Int,
        thresholds: ReviewTierThresholds = ReviewTierSettings.thresholds
    ) -> ReviewTier {
        switch strategy {
        case .auto: return tier(lines: lines, files: files, thresholds: thresholds)
        case .quickPass: return .quick
        case .singlePass: return .standard
        case .twoAgents: return .large
        case .fourAgents, .parallelAgents: return .extraLarge
        }
    }

    /// Agents for a tier, restricted to the preset's enabled areas. Empty means single pass.
    static func groups(for tier: ReviewTier, enabledAreas: Set<ReviewFocusArea>, model: (ReviewFocusArea) -> String = { ReviewModelSettings.model(for: $0, provider: .claudeCode) }) -> [ReviewAgentGroup] {
        let ordered = ReviewFocusArea.allCases.filter { enabledAreas.contains($0) }
        guard ordered.count > 1 else { return [] }
        switch tier {
        case .quick, .standard:
            return []
        case .large:
            let deep = deepAreas.filter { enabledAreas.contains($0) }
            let light = lightAreas.filter { enabledAreas.contains($0) }
            var result: [ReviewAgentGroup] = []
            if let lead = deep.first { result.append(ReviewAgentGroup(lead: lead, areas: deep, model: model(lead))) }
            if let lead = light.first { result.append(ReviewAgentGroup(lead: lead, areas: light, model: model(lead))) }
            // Every enabled area sits in exactly one of the two lists, so nothing is dropped
            return result.count > 1 ? result : []
        case .extraLarge:
            return ordered.map { ReviewAgentGroup(lead: $0, areas: [$0], model: model($0)) }
        }
    }

    /// Fixed review levels group related lenses so four agents cover all eight areas without
    /// paying for an agent per area. An empty/single group falls back to one full-prompt pass.
    private static func fixedGroups(
        strategy: ReviewStrategy,
        enabledAreas: Set<ReviewFocusArea>,
        model: (ReviewFocusArea) -> String
    ) -> [ReviewAgentGroup] {
        let partitions: [[ReviewFocusArea]]
        switch strategy {
        case .twoAgents:
            partitions = [
                [.bugs, .security, .errorHandling],
                [.performance, .testing, .style, .documentation, .simplification]
            ]
        case .fourAgents:
            partitions = [
                [.bugs, .errorHandling],
                [.security],
                [.performance, .testing],
                [.style, .documentation, .simplification]
            ]
        default:
            return []
        }
        let groups = partitions.compactMap { partition -> ReviewAgentGroup? in
            let areas = partition.filter { enabledAreas.contains($0) }
            guard let lead = areas.first else { return nil }
            return ReviewAgentGroup(lead: lead, areas: areas, model: model(lead))
        }
        return groups.count > 1 ? groups : []
    }

    /// The whole decision in one call
    static func plan(
        strategy: ReviewStrategy,
        lines: Int?,
        files: Int,
        enabledAreas: Set<ReviewFocusArea>,
        thresholds: ReviewTierThresholds = ReviewTierSettings.thresholds,
        model: (ReviewFocusArea) -> String = { ReviewModelSettings.model(for: $0, provider: .claudeCode) },
        forcedTier: ReviewTier? = nil
    ) -> ReviewPlan {
        let chosen = forcedTier ?? tier(strategy: strategy, lines: lines, files: files, thresholds: thresholds)
        let groups = forcedTier == nil && (strategy == .twoAgents || strategy == .fourAgents)
            ? fixedGroups(strategy: strategy, enabledAreas: enabledAreas, model: model)
            : groups(for: chosen, enabledAreas: enabledAreas, model: model)
        return ReviewPlan(tier: chosen, groups: groups, toolBudget: thresholds.budget(for: chosen), changedLines: lines, changedFiles: files)
    }

    // MARK: Risk paths

    /// The least a PR that touches a repository's risk path is reviewed with. Risk only raises a
    /// review: a plan or an effort already at or above these stays as chosen.
    static let riskMinimumTier: ReviewTier = .large
    static let riskMinimumEffort = "high"

    /// The first risk glob a changed file matches, nil when the PR touches none
    static func riskPattern(changedFiles: [String], patterns: [String]) -> String? {
        patterns.first { pattern in changedFiles.contains { GlobPattern.matches(pattern, path: $0) } }
    }

    /// The tier to force for a risk path, nil when the planned tier is already deep enough
    static func tierRaisedForRisk(_ planned: ReviewTier) -> ReviewTier? {
        let order = ReviewTier.allCases
        guard let current = order.firstIndex(of: planned), let minimum = order.firstIndex(of: riskMinimumTier),
              current < minimum else { return nil }
        return riskMinimumTier
    }

    /// The effort to force for a risk path, nil when the resolved effort is already high enough.
    /// The CLI default is left alone: the app cannot rank an effort it does not send.
    static func effortRaisedForRisk(_ resolved: String) -> String? {
        let order = ReviewEffortSettings.choices.map(\.id).filter { $0 != ReviewEffortSettings.inherit }
        guard let current = order.firstIndex(of: resolved), let minimum = order.firstIndex(of: riskMinimumEffort),
              current < minimum else { return nil }
        return riskMinimumEffort
    }

    /// Whether the app must ask before spending on this PR
    static func requiresConfirmation(lines: Int?, thresholds: ReviewTierThresholds = ReviewTierSettings.thresholds) -> Bool {
        guard let lines else { return false }
        return lines > thresholds.confirmAboveLines
    }
}

// MARK: - Oversized PRs

/// What to do when a PR is above the confirmation line
/// What a review does when the PR is not at 100%
enum ReadinessPolicy: Sendable, Equatable {
    /// Show what is unfinished and let the person decide (a review they clicked)
    case ask
    /// Check, and refuse without asking, so a queue reports the PR instead of spending on it
    case skip
    /// Do not check: the watcher has already checked for itself, or the person picked these PRs
    case allow
}

enum OversizedPolicy: Sendable {
    /// Show a dialog and continue only if the user allows it
    case ask
    /// Refuse without asking (batch queues cannot prompt per item)
    case skip
    /// The user already agreed
    case allow
}

enum ReviewGateError: LocalizedError {
    case oversized(lines: Int, limit: Int)
    case declined(lines: Int)
    case noNewCommits(sha: String)
    /// The PR is not at 100%. Carries the issues so a caller can offer the note to the author.
    case notReady(issues: [String])
    /// Another review of the same PR is still preparing or running
    case alreadyRunning

    var errorDescription: String? {
        switch self {
        case .oversized(let lines, let limit):
            return "Skipped: \(lines) changed lines exceed the \(limit)-line limit. Review it individually to confirm."
        case .declined(let lines):
            return "Not reviewed: \(lines) changed lines, declined by user."
        case .noNewCommits(let sha):
            return "No new commits since the last review (\(sha.prefix(7)))."
        case .notReady(let issues):
            return "Not reviewed: the PR is not ready (\(issues.joined(separator: " · ")))."
        case .alreadyRunning:
            return "Not started: a review of this PR is already running."
        }
    }
}
