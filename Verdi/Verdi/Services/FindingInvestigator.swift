import Foundation
import Observation

/// nil inherits the provider's global choice; an empty string explicitly uses the CLI default.
struct FindingVerificationOverride: Codable, Equatable, Hashable, Sendable {
    var model: String?
    var effort: String?
    var automaticallyRevalidate: Bool?
}

/// Provider-scoped verification preferences, independent of review presets and single-pass settings.
struct FindingVerificationSettings: Equatable, Sendable {
    var model: String
    var effort: String
    var automaticallyRevalidate = false

    static func modelKey(for provider: PRReviewProviderType) -> String { "review.verification.\(provider.rawValue).model" }
    static func effortKey(for provider: PRReviewProviderType) -> String { "review.verification.\(provider.rawValue).effort" }
    static func automaticKey(for provider: PRReviewProviderType) -> String { "review.verification.\(provider.rawValue).automatic" }

    static func load(for provider: PRReviewProviderType, repository: ConfiguredRepository? = nil,
                     defaults: UserDefaults = .standard) -> Self {
        let override = repository?.verificationOverrides[provider.rawValue]
        return Self(model: override?.model ?? defaults.string(forKey: modelKey(for: provider))
                ?? BuiltInPresets.defaultPreset.resolvedSinglePassModel(for: provider),
             effort: override?.effort ?? defaults.string(forKey: effortKey(for: provider)) ?? "medium",
             automaticallyRevalidate: override?.automaticallyRevalidate ?? defaults.bool(forKey: automaticKey(for: provider)))
    }

    func save(for provider: PRReviewProviderType, defaults: UserDefaults = .standard) {
        defaults.set(model, forKey: Self.modelKey(for: provider))
        defaults.set(effort, forKey: Self.effortKey(for: provider))
        defaults.set(automaticallyRevalidate, forKey: Self.automaticKey(for: provider))
    }

    enum Field: Sendable { case model, effort, automaticallyRevalidate }

    /// Writes one choice only, so the others keep following their inherited defaults.
    func save(_ field: Field, for provider: PRReviewProviderType, defaults: UserDefaults = .standard) {
        switch field {
        case .model: defaults.set(model, forKey: Self.modelKey(for: provider))
        case .effort: defaults.set(effort, forKey: Self.effortKey(for: provider))
        case .automaticallyRevalidate: defaults.set(automaticallyRevalidate, forKey: Self.automaticKey(for: provider))
        }
    }
}

/// Verification uses explicit model/effort preferences with Balanced defaults.
/// Tool budgets are requests to the agent, not provider-enforced spending limits.
enum FindingVerificationPolicy {
    /// A bundle keeps six calls per claim up to a ceiling; a flat cap left a large bundle with
    /// one or two calls per claim, so most came back needs_human.
    static func toolBudget(findingCount: Int, bundled: Bool) -> Int {
        bundled ? min(30, max(1, findingCount) * 6) : 8
    }

    static func automaticCandidates(in findings: [PRRecommendation]) -> [PRRecommendation] {
        findings.filter { $0.confidence == .medium || $0.confidence == .high }
    }

    static func request(operation: ReviewProviderOperation, prURL: URL, prompt: String,
                        settings: FindingVerificationSettings, agentContext: ReviewAgentContextConfiguration) -> ReviewProviderRequest {
        ReviewProviderRequest(operation: operation, prURL: prURL, prompt: prompt,
            model: ReviewModelSettings.flagValue(settings.model),
            effort: ReviewEffortSettings.flagValue(settings.effort), agentContext: agentContext)
    }
}

// MARK: - Durable verification history

/// One provider invocation, independent of the latest verdict shown under each finding.
struct VerificationRunRecord: Codable, Identifiable, Sendable, Equatable {
    enum Outcome: String, Codable, Sendable { case running, completed, failed, stopped }
    struct Activity: Codable, Sendable, Equatable {
        var id: Int
        var kind: String
        var text: String
    }
    var id: UUID
    var reviewID: UUID
    var repoPath: String
    var prNumber: String
    var reviewedSHA: String?
    var mergeBaseSHA: String?
    var providerType: PRReviewProviderType?
    var findingIDs: [UUID]
    var findingTitles: [String]
    var isBundled: Bool
    var resumedSession: Bool
    var modelLabel: String
    var sessionID: String?
    var startedAt: Date
    var finishedAt: Date?
    var updatedAt: Date
    var outcome: Outcome
    var toolCalls: Int?
    var requestedToolBudget: Int?
    var usage: ReviewUsage?
    var activity: [Activity]
    var results: [FindingInvestigation]
    var legacy: Bool = false
    var warning: String? = nil

    static func directory(forReviewFile file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("verification-runs")
    }

    static func load(from data: Data) throws -> Self {
        try StorageSchema.decode(Self.self, from: data, version: 1, decoder: ReviewContextPack.decoder)
    }

    static func readAll(in directory: URL) -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            (try? Data(contentsOf: $0)).flatMap { try? load(from: $0) }
        }.sorted { $0.startedAt > $1.startedAt }
    }
}

/// Serializes checkpoints and keeps a late running checkpoint from replacing a completed run.
actor VerificationRunArchive {
    static let shared = VerificationRunArchive()

    func load(in directory: URL, legacyTemplate: VerificationRunRecord? = nil,
              previousResults: [FindingInvestigation] = []) -> [VerificationRunRecord] {
        if let legacyTemplate, !previousResults.isEmpty {
            try? importLegacy(using: legacyTemplate, in: directory, previousResults: previousResults)
        }
        return VerificationRunRecord.readAll(in: directory)
    }

    func save(_ record: VerificationRunRecord, in directory: URL, previousResults: [FindingInvestigation]) throws {
        try importLegacy(using: record, in: directory, previousResults: previousResults)
        try write(record, in: directory)
    }

    private func importLegacy(using record: VerificationRunRecord, in directory: URL,
                              previousResults: [FindingInvestigation]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = directory.appending(path: "legacy-import-complete")
        if !FileManager.default.fileExists(atPath: marker.path) {
            // Only recover still-available older results; do not invent missing activity or earlier verdicts.
            let groups = Dictionary(grouping: previousResults) {
                $0.sessionId ?? "\($0.recommendationId)-\($0.createdAt.timeIntervalSince1970)"
            }
            for (key, results) in groups {
                guard let latest = results.max(by: { $0.createdAt < $1.createdAt }) else { continue }
                let usage = results.compactMap(\.usage).first
                let legacy = VerificationRunRecord(
                    id: FindingInvestigation.identity(forExternalCommentID: "legacy-verification-" + key),
                    reviewID: record.reviewID, repoPath: record.repoPath, prNumber: record.prNumber,
                    reviewedSHA: record.reviewedSHA, mergeBaseSHA: record.mergeBaseSHA,
                    providerType: nil, findingIDs: results.map(\.recommendationId), findingTitles: [],
                    isBundled: results.count > 1, resumedSession: latest.resumedSession, modelLabel: latest.model,
                    sessionID: latest.sessionId,
                    startedAt: latest.createdAt.addingTimeInterval(-Double(usage?.durationMs ?? 0) / 1000),
                    finishedAt: latest.createdAt, updatedAt: latest.createdAt, outcome: .completed,
                    toolCalls: nil, requestedToolBudget: nil, usage: usage, activity: [], results: results, legacy: true
                )
                try write(legacy, in: directory)
            }
            try Data("1".utf8).write(to: marker, options: .atomic)
        }
    }

    private func write(_ record: VerificationRunRecord, in directory: URL) throws {
        let file = directory.appending(path: record.id.uuidString + ".json")
        if FileManager.default.fileExists(atPath: file.path) {
            let previous = try VerificationRunRecord.load(from: Data(contentsOf: file))
            guard previous.updatedAt < record.updatedAt,
                  previous.outcome == .running || record.outcome != .running else { return }
        }
        let data = try StorageSchema.encode(record, version: 1, encoder: ReviewContextPack.encoder)
        try data.write(to: file, options: .atomic)
    }
}

/// Code-free projection for the separately configured review ledger mirror.
struct VerificationRunSummary: Codable, Identifiable, Sendable, Equatable {
    var id: UUID
    var reviewID: UUID
    var repoPath: String
    var prNumber: String
    var reviewedSHA: String?
    var providerType: PRReviewProviderType?
    var findingIDs: [UUID]
    var isBundled: Bool
    var resumedSession: Bool
    var modelLabel: String
    var startedAt: Date
    var finishedAt: Date?
    var updatedAt: Date
    var outcome: VerificationRunRecord.Outcome
    var toolCalls: Int?
    var requestedToolBudget: Int?
    var usage: ReviewUsage?
    var verdicts: [String: InvestigationVerdict]
    var warning: String? = nil

    init(_ run: VerificationRunRecord) {
        id = run.id; reviewID = run.reviewID; repoPath = run.repoPath; prNumber = run.prNumber
        reviewedSHA = run.reviewedSHA; providerType = run.providerType; findingIDs = run.findingIDs
        isBundled = run.isBundled; resumedSession = run.resumedSession; modelLabel = run.modelLabel
        startedAt = run.startedAt; finishedAt = run.finishedAt; updatedAt = run.updatedAt
        outcome = run.outcome; toolCalls = run.toolCalls; usage = run.usage
        requestedToolBudget = run.requestedToolBudget
        warning = run.warning
        verdicts = Dictionary(run.results.map { ($0.recommendationId.uuidString, $0.verdict) }, uniquingKeysWith: { _, last in last })
    }
}

// MARK: - Result

enum InvestigationVerdict: String, Codable, Equatable, Sendable {
    case confirmed
    case refuted
    case needsHuman = "needs_human"

    var displayName: String {
        switch self {
        case .confirmed: "Confirmed"
        case .refuted: "Refuted"
        case .needsHuman: "Needs a human"
        }
    }
}

/// What a focused agent concluded about one finding
struct FindingInvestigation: Codable, Equatable, Sendable {
    var recommendationId: UUID
    /// Set for investigations of GitHub comments; nil on legacy finding investigations.
    var externalCommentId: String? = nil
    var verdict: InvestigationVerdict
    /// Two or three sentences
    var summary: String
    /// Bullet list with file:line references
    var evidence: String
    /// Unified diff of the minimal fix, empty when none
    var fix: String?
    var usage: ReviewUsage?
    var sessionId: String?
    var model: String
    /// True when the original review agent's session was resumed
    var resumedSession: Bool
    var createdAt: Date
    /// Provider context limitations disclosed for this run; absent on older investigations.
    var contextWarning: String? = nil
    /// Set when a re-review copied this verdict from an earlier review: the commit it was reached at
    var verifiedAtSha: String?

    /// Stable local key for an external comment across views and app launches.
    static func identity(forExternalCommentID id: String) -> UUID {
        var first: UInt64 = 14_695_981_039_346_656_037
        for byte in id.utf8 { first = (first ^ UInt64(byte)) &* 1_099_511_628_211 }
        var second: UInt64 = 7_809_847_782_465_536_322
        for byte in id.utf8.reversed() { second = (second ^ UInt64(byte)) &* 1_099_511_628_211 }
        var bytes = (0..<8).map { UInt8(truncatingIfNeeded: first >> ($0 * 8)) }
            + (0..<8).map { UInt8(truncatingIfNeeded: second >> ($0 * 8)) }
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Sibling of the review markdown: `foo.md` → `foo.investigations.json`
    static func url(forReviewFile reviewFile: URL) -> URL {
        reviewFile.deletingPathExtension().appendingPathExtension("investigations.json")
    }

    /// Envelope version of `<review>.investigations.json`
    static let schemaVersion: StorageSchema.Version = 1

    static func loadList(from data: Data) throws -> [FindingInvestigation] {
        try StorageSchema.decode([FindingInvestigation].self, from: data, version: schemaVersion, decoder: ReviewContextPack.decoder)
    }

    static func encodeList(_ list: [FindingInvestigation]) throws -> Data {
        try StorageSchema.encode(list, version: schemaVersion, encoder: ReviewContextPack.encoder)
    }

    /// Everything as markdown, for pasting into a PR thread or a ticket
    var markdown: String {
        var md = "**Investigation: \(verdict.displayName)**\n\n\(summary)"
        if !evidence.isEmpty { md += "\n\n**Evidence**\n\(evidence)" }
        if let fix, !fix.isEmpty { md += "\n\n**Proposed fix**\n```diff\n\(fix)\n```" }
        return md
    }

    /// Section appended to the finding's comment so the investigation posts with it.
    /// The fix is included only when it is not already attached as a suggestion block.
    func commentAddendum(includeFix: Bool) -> String {
        var md = "\n\n---\n**Investigation (\(verdict.displayName.lowercased()))**: \(summary)"
        if !evidence.isEmpty { md += "\n\nEvidence:\n\(evidence)" }
        if includeFix, let fix, !fix.isEmpty { md += "\n\nProposed fix:\n```diff\n\(fix)\n```" }
        return md
    }
}

// MARK: - Block Parser

/// The `<investigation>` block the agent returns
enum InvestigationParser {
    static let openTag = "<investigation>"
    static let closeTag = "</investigation>"

    /// A bundle must return one independently attributable verdict per selected finding.
    static func parseBundle(from content: String, expectedIDs: Set<UUID>) -> [UUID: Payload] {
        guard let start = content.range(of: "<investigations>"),
              let end = content.range(of: "</investigations>", range: start.upperBound..<content.endIndex),
              let data = String(content[start.upperBound..<end.lowerBound]).data(using: .utf8),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var results: [UUID: Payload] = [:]
        var duplicates: Set<UUID> = []
        var seen: Set<UUID> = []
        for entry in entries {
            guard let rawID = entry["id"] as? String, let id = UUID(uuidString: rawID), expectedIDs.contains(id) else { continue }
            if !seen.insert(id).inserted { duplicates.insert(id) }
            guard let encoded = try? JSONSerialization.data(withJSONObject: entry),
                  let json = String(data: encoded, encoding: .utf8),
                  let payload = parse(from: openTag + json + closeTag) else { continue }
            results[id] = payload
        }
        for id in duplicates { results[id] = nil }
        return results
    }

    struct Payload: Equatable {
        let verdict: InvestigationVerdict
        let summary: String
        let evidence: String
        let fix: String?
    }

    static let promptInstructions = """
    Answer with your reasoning first, then end with exactly one block in this form:

    <investigation>
    {"verdict": "confirmed|refuted|needs_human", "summary": "two or three sentences", "evidence": "- point with file:line\\n- point", "fix": ""}
    </investigation>

    "confirmed" means you verified the problem in the code; "refuted" means the finding is wrong or already handled; \
    "needs_human" means it depends on runtime behaviour or product intent you cannot check. \
    Verify the claim only. Do not produce or apply a fix; leave fix empty.
    """

    /// The block's payload; nil when missing or unreadable
    static func parse(from content: String) -> Payload? {
        guard let start = content.range(of: openTag),
              let end = content.range(of: closeTag, range: start.upperBound..<content.endIndex) else { return nil }
        var json = String(content[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Tolerate a code fence inside the block
        if let first = json.firstIndex(of: "{"), let last = json.lastIndex(of: "}"), first < last {
            json = String(json[first...last])
        }
        struct Loose: Decodable { let verdict: String; let summary: String?; let evidence: String?; let fix: String? }
        guard let data = json.data(using: .utf8), let loose = try? JSONDecoder().decode(Loose.self, from: data),
              let verdict = InvestigationVerdict(rawValue: loose.verdict.lowercased()) else { return nil }
        let fix = loose.fix?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Payload(
            verdict: verdict,
            summary: loose.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            evidence: loose.evidence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            fix: (fix?.isEmpty ?? true) ? nil : fix
        )
    }

    /// Content without the block, trimmed
    static func strip(from content: String) -> String {
        var cleaned = content
        while let start = cleaned.range(of: openTag), let end = cleaned.range(of: closeTag, range: start.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Progress

/// Live state of one running investigation, for the recommendation row
@MainActor
@Observable
final class InvestigationProgress: Identifiable {
    let id: UUID
    let startedAt: Date
    var finishedAt: Date?
    var isBundled = false
    var processRecommendationID: UUID?
    var findingTitles: [String] = []
    var modelLabel = ""
    var findingIDs: [UUID] = []
    var providerType: PRReviewProviderType?
    var reviewedSHA: String?
    var mergeBaseSHA: String?
    var sessionID: String?
    var resumedSession = false
    var wasStopped = false
    var savedResults: [FindingInvestigation] = []
    var historySaveError: String?
    var entries: [ReviewLogEntry] = []
    private var nextEntryID = 0

    init(id: UUID = UUID(), startedAt: Date = Date()) {
        self.id = id
        self.startedAt = startedAt
    }

    convenience init(saved run: VerificationRunRecord) {
        self.init(id: run.id, startedAt: run.startedAt)
        isBundled = run.isBundled
        findingIDs = run.findingIDs
        findingTitles = run.findingTitles.isEmpty ? run.findingIDs.map { "Finding \($0.uuidString.prefix(8))" } : run.findingTitles
        modelLabel = run.modelLabel
        warning = run.warning ?? run.results.compactMap(\.contextWarning).first
        usage = run.usage
        toolCalls = run.toolCalls ?? 0
        toolCountKnown = run.toolCalls != nil
        savedResults = run.results
        finishedAt = run.finishedAt ?? run.updatedAt
        isRunning = false
        switch run.outcome {
        case .running: status = "Interrupted before completion — showing the last saved checkpoint"
        case .completed: status = run.legacy ? "Older result — only previously available metadata was recovered" : "Verification complete"
        case .failed:
            status = "Verification failed"
            error = status
        case .stopped:
            status = "Stopped"
            wasStopped = true
        }
        entries = run.activity.map { activity in
            let kind: ReviewLogEntry.Kind
            switch activity.kind {
            case "phase": kind = .phase
            case "tool": kind = .toolCall("Saved")
            case "failure": kind = .failure
            default: kind = .status
            }
            return .init(id: activity.id, kind: kind, area: nil, text: activity.text)
        }
    }

    func appendActivity(_ text: String, kind: ReviewLogEntry.Kind = .status) {
        entries.append(ReviewLogEntry(id: nextEntryID, kind: kind, area: nil, text: text))
        nextEntryID += 1
        if entries.count > 200 { entries.removeFirst(entries.count - 200) }
    }

    func recordModelFallback(from previous: String, to next: String, providerName: String) {
        let notice = "\(previous) unavailable; verification switched to \(next). Your model preference is unchanged."
        warning = [warning, notice].compactMap { $0 }.joined(separator: "\n")
        modelLabel = "\(providerName) · \(next)"
        status = "Retrying with \(next)…"
        // Notices are wrapping prose, not section headings.
        appendActivity(notice)
    }

    func recordToolCall(_ call: ReviewToolCall) {
        guard isRunning else { return }
        status = "Investigating…"
        toolCalls += 1
        lastActivity = call.summary
        // Retain progress metadata only, excluding shell arguments and model output.
        appendActivity(call.name == "Read" ? call.summary : call.name, kind: .toolCall(call.name))
    }
    var status = "Starting…"
    var toolCalls = 0
    var toolCountKnown = true
    var requestedToolBudget: Int?
    var lastActivity: String?
    var usage: ReviewUsage?
    var error: String?
    var warning: String?
    var isRunning = true

    func record(for review: ReviewedPR) -> VerificationRunRecord {
        let activities = entries.map { entry -> VerificationRunRecord.Activity in
            let kind: String
            switch entry.kind {
            case .phase: kind = "phase"
            case .toolCall: kind = "tool"
            case .failure: kind = "failure"
            default: kind = "status"
            }
            return .init(id: entry.id, kind: kind, text: entry.text)
        }
        return VerificationRunRecord(
            id: id, reviewID: review.id, repoPath: review.repoPath, prNumber: review.prNumber,
            reviewedSHA: reviewedSHA, mergeBaseSHA: mergeBaseSHA, providerType: providerType,
            findingIDs: findingIDs, findingTitles: findingTitles, isBundled: isBundled,
            resumedSession: resumedSession, modelLabel: modelLabel, sessionID: sessionID,
            startedAt: startedAt, finishedAt: finishedAt, updatedAt: Date(),
            outcome: isRunning ? .running : wasStopped ? .stopped : error == nil ? .completed : .failed,
            toolCalls: toolCalls, requestedToolBudget: requestedToolBudget, usage: usage, activity: activities, results: savedResults,
            warning: warning
        )
    }

    /// One line for the row
    var line: String {
        if let error { return error }
        var parts = [status]
        if toolCalls > 0 { parts.append("\(toolCalls) tool call\(toolCalls == 1 ? "" : "s")") }
        if let lastActivity { parts.append(lastActivity) }
        return parts.joined(separator: " · ")
    }
}

/// All investigations in flight plus the ones finished this session, keyed by recommendation id
@MainActor
@Observable
final class InvestigationCenter {
    static let shared = InvestigationCenter()

    var progress: [UUID: InvestigationProgress] = [:]
    var results: [UUID: FindingInvestigation] = [:]
    /// Every finding in a bundle routes Stop to the same provider process.
    var bundleLeaders: [UUID: UUID] = [:]
    /// Latest shared activity per review, retained even when a member is checked again individually.
    var bundleProgressByReview: [UUID: InvestigationProgress] = [:]
    var historyRevisionByReview: [UUID: Int] = [:]

    func isRunning(_ id: UUID) -> Bool {
        progress[id]?.isRunning ?? false
    }

    /// Pseudo PR number used with `ReviewProcessRegistry`, so Stop can reach the process
    nonisolated static func processNumber(prNumber: String, recommendationId: UUID) -> String {
        "\(prNumber)#investigate-\(recommendationId.uuidString.prefix(8))"
    }

    /// Which saved agent to resume for a finding: the one whose area matches its type, else any with a session
    nonisolated static func resumableAgent(for finding: PRRecommendation, in pack: ReviewContextPack?) -> ReviewAgentContext? {
        guard let pack else { return nil }
        let area: ReviewFocusArea? = switch finding.type {
        case .bug: .bugs
        case .security: .security
        case .performance: .performance
        case .style: .style
        case .testing: .testing
        case .documentation: .documentation
        case .refactoring: .simplification
        case .policy, .general: nil
        }
        let withSession = pack.agents.filter { $0.sessionId != nil && !$0.label.hasPrefix("Previous · ") }
        return withSession.first { $0.leadArea == area } ?? withSession.first { $0.leadArea == nil } ?? withSession.first
    }
}

extension FindingInvestigation {
    /// The verdict to show for a finding. A run in flight or just finished wins over the one
    /// stored on disk, so a rerun replaces the old answer instead of hiding behind it. Both the
    /// recommendation list and the diff resolve it this way.
    static func current(
        for id: UUID,
        live: [UUID: FindingInvestigation],
        saved: [UUID: FindingInvestigation]
    ) -> FindingInvestigation? {
        live[id] ?? saved[id]
    }
}
