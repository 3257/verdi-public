import Foundation

// MARK: - Sample

/// One review, flattened from the files on disk into what the report needs
struct ReviewSample: Equatable, Sendable {
    var id: UUID? = nil
    var provider: PRReviewProviderType? = nil
    let reviewedAt: Date
    let repoPath: String
    /// `ReviewTier.rawValue` from the context pack; nil for reviews before tiers
    let tier: String?
    let models: [String]
    let usage: ReviewUsage?
    let recommendations: [PRRecommendation]
    let postedIds: Set<String>
    /// Verdicts of investigated findings, keyed by recommendation id
    let verdicts: [UUID: InvestigationVerdict]
    /// Present for incremental reviews
    let outcomes: FindingOutcomes?
    /// Present only when this sample came from the compact mirror rather than local review files.
    var ledgerEntry: ReviewLedgerEntry? = nil
    /// What authors did with posted findings, read once the PR settled; empty until then
    var authorOutcomes: [UUID: PostedFindingOutcome.Label] = [:]
}

/// What authors did with posted findings on settled PRs, grouped by one property of the finding
struct AuthorOutcomeCalibration: Equatable, Sendable {
    enum Dimension: String, CaseIterable, Identifiable, Sendable {
        case type = "Type"
        case severity = "Severity"
        case confidence = "Confidence"
        case verification = "Verification"
        case repository = "Repository"
        var id: String { rawValue }
    }

    struct Row: Equatable, Sendable, Identifiable {
        let key: String
        var counts: [PostedFindingOutcome.Label: Int] = [:]
        var id: String { key }
        var total: Int { counts.values.reduce(0, +) }

        func rate(_ labels: PostedFindingOutcome.Label...) -> Double {
            total == 0 ? 0 : Double(labels.reduce(0) { $0 + counts[$1, default: 0] }) / Double(total)
        }
    }

    var all = Row(key: "All")
    var rows: [Dimension: [Row]] = [:]

    /// Findings with no reply on a PR that is still open are left out: nothing has happened yet
    static func build(from samples: [ReviewSample]) -> AuthorOutcomeCalibration {
        var result = AuthorOutcomeCalibration()
        var grouped: [Dimension: [String: Row]] = [:]
        for sample in samples {
            for finding in sample.recommendations {
                guard let label = sample.authorOutcomes[finding.id], label != .pending else { continue }
                result.all.counts[label, default: 0] += 1
                let keys: [Dimension: String] = [
                    .type: finding.type.rawValue,
                    .severity: finding.severity.rawValue,
                    .confidence: finding.confidence.rawValue,
                    .verification: sample.verdicts[finding.id]?.rawValue ?? "not verified",
                    .repository: sample.repoPath
                ]
                for (dimension, key) in keys {
                    grouped[dimension, default: [:]][key, default: Row(key: key)].counts[label, default: 0] += 1
                }
            }
        }
        result.rows = grouped.mapValues { rows in
            rows.values.sorted { $0.total != $1.total ? $0.total > $1.total : $0.key < $1.key }
        }
        return result
    }
}

enum CalibrationProviderFilter: Hashable, Identifiable, Sendable {
    case all
    case provider(PRReviewProviderType)
    case unknown

    static let allCases: [CalibrationProviderFilter] = [
        .all, .provider(.claudeCode), .provider(.codex), .provider(.custom), .unknown
    ]

    var id: String {
        switch self {
        case .all: "all"
        case .provider(let provider): provider.rawValue
        case .unknown: "unknown"
        }
    }

    var label: String {
        switch self {
        case .all: "All providers"
        case .provider(let provider): provider.displayName
        case .unknown: "Unknown provider"
        }
    }

    func includes(_ sample: ReviewSample) -> Bool {
        switch self {
        case .all: true
        case .provider(let provider): sample.provider == provider
        case .unknown: sample.provider == nil
        }
    }
}

// MARK: - Report

/// Counts per finding type: how often each area produces findings that get acted on
struct AreaCalibration: Equatable, Sendable, Identifiable {
    let type: RecommendationType
    var findings = 0
    var posted = 0
    var investigated = 0
    var confirmed = 0
    var refuted = 0
    var needsHuman = 0
    var bySeverity: [RecommendationSeverity: Int] = [:]

    var id: String { type.rawValue }
    var postedRate: Double { findings == 0 ? 0 : Double(posted) / Double(findings) }
    /// Confirmed over confirmed plus refuted; nil when nothing was decided
    var precision: Double? {
        let decided = confirmed + refuted
        return decided == 0 ? nil : Double(confirmed) / Double(decided)
    }
}

/// Cost and output per tier
struct TierCalibration: Equatable, Sendable, Identifiable {
    let tier: String
    var reviews = 0
    var totalCost = 0.0
    var totalTokens = 0
    var totalTurns = 0
    var findings = 0
    var posted = 0
    /// Reviews whose finding count is known; older ledger rows saved none
    var countedReviews = 0
    var models: [String: Int] = [:]

    var id: String { tier }
    var averageCost: Double { reviews == 0 ? 0 : totalCost / Double(reviews) }
    var averageTokens: Int { reviews == 0 ? 0 : totalTokens / reviews }
    var averageTurns: Double { reviews == 0 ? 0 : Double(totalTurns) / Double(reviews) }
    var averageFindings: Double { countedReviews == 0 ? 0 : Double(findings) / Double(countedReviews) }
    /// "sonnet ×3, default ×2"
    var modelMix: String {
        models.sorted { $0.value > $1.value }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
    }
}

/// What the incremental reviews said about earlier findings
struct IncrementalCalibration: Equatable, Sendable {
    var reviews = 0
    var addressed = 0
    var stillOpen = 0
    var obsolete = 0
    var newFindings = 0

    var previousTotal: Int { addressed + stillOpen + obsolete }
    var addressedRate: Double { previousTotal == 0 ? 0 : Double(addressed) / Double(previousTotal) }
}

struct RepositoryCalibration: Equatable, Sendable, Identifiable {
    let repoPath: String
    var reviews = 0
    var totalCost = 0.0
    var findings = 0
    var posted = 0
    var id: String { repoPath }
    var postedRate: Double { findings == 0 ? 0 : Double(posted) / Double(findings) }
}

/// Findings and posted findings of one review. An older ledger schema saved posted findings with
/// a finding count of 0, so a count below the posted count is unknown, not zero: such a review
/// adds nothing to the counted totals and is reported as uncounted instead.
struct ReviewCounts {
    var findings = 0
    var posted = 0
    var uncountedReviews = 0
    var uncountedPosted = 0

    init(_ sample: ReviewSample) {
        let findings = sample.ledgerEntry?.findingCount ?? sample.recommendations.count
        let posted = sample.ledgerEntry?.postedCount
            ?? sample.recommendations.filter { sample.postedIds.contains($0.id.uuidString) }.count
        if findings >= posted {
            self.findings = findings
            self.posted = posted
        } else {
            uncountedReviews = 1
            uncountedPosted = posted
        }
    }
}

struct CalibrationReport: Equatable, Sendable {
    var reviews = 0
    var repositories = 0
    var totalCost = 0.0
    var findings = 0
    var posted = 0
    var rejected = 0
    var carried = 0
    var investigated = 0
    /// Older ledger rows saved posted findings with a finding count of 0. Their findings are
    /// unknown, so these reviews stay out of every posted rate.
    var reviewsWithoutFindingCount = 0
    var postedWithoutFindingCount = 0
    var areas: [AreaCalibration] = []
    var tiers: [TierCalibration] = []
    var repositoryBreakdowns: [RepositoryCalibration] = []
    var incremental = IncrementalCalibration()
    var authorOutcomes = AuthorOutcomeCalibration()
    var since: Date?

    var averageCostPerReview: Double { reviews == 0 ? 0 : totalCost / Double(reviews) }
    /// What one posted finding cost on average; nil until something was posted
    var costPerPostedFinding: Double? {
        let allPosted = posted + postedWithoutFindingCount
        return allPosted == 0 ? nil : totalCost / Double(allPosted)
    }
    var postedRate: Double { findings == 0 ? 0 : Double(posted) / Double(findings) }

    /// Aggregate samples. Areas and tiers are sorted by finding count, most first.
    static func build(from samples: [ReviewSample], providerFilter: CalibrationProviderFilter = .all) -> CalibrationReport {
        var report = CalibrationReport()
        var areas: [RecommendationType: AreaCalibration] = [:]
        var tiers: [String: TierCalibration] = [:]
        var repositoryBreakdowns: [String: RepositoryCalibration] = [:]
        var repos = Set<String>()

        for sample in samples where providerFilter.includes(sample) {
            report.reviews += 1
            repos.insert(sample.repoPath)
            report.totalCost += sample.usage?.costUSD ?? 0
            report.since = report.since.map { min($0, sample.reviewedAt) } ?? sample.reviewedAt

            let counts = ReviewCounts(sample)
            let findingCount = counts.findings
            let postedCount = counts.posted
            report.reviewsWithoutFindingCount += counts.uncountedReviews
            report.postedWithoutFindingCount += counts.uncountedPosted
            report.findings += findingCount
            report.posted += postedCount
            report.rejected += sample.ledgerEntry?.rejectedCount ?? 0
            report.carried += sample.ledgerEntry?.carriedCount ?? 0

            var repository = repositoryBreakdowns[sample.repoPath] ?? RepositoryCalibration(repoPath: sample.repoPath)
            repository.reviews += 1
            repository.totalCost += sample.usage?.costUSD ?? 0
            repository.findings += findingCount
            repository.posted += postedCount
            repositoryBreakdowns[sample.repoPath] = repository

            let tierKey = sample.tier ?? "untiered"
            var tier = tiers[tierKey] ?? TierCalibration(tier: tierKey)
            tier.reviews += 1
            tier.totalCost += sample.usage?.costUSD ?? 0
            tier.totalTokens += sample.usage?.totalTokens ?? 0
            tier.totalTurns += sample.usage?.turns ?? 0
            tier.findings += findingCount
            tier.posted += postedCount
            tier.countedReviews += 1 - counts.uncountedReviews
            for model in sample.models.isEmpty ? ["default"] : sample.models {
                tier.models[model, default: 0] += 1
            }

            for rec in sample.recommendations {
                var area = areas[rec.type] ?? AreaCalibration(type: rec.type)
                area.findings += 1
                area.bySeverity[rec.severity, default: 0] += 1
                if sample.postedIds.contains(rec.id.uuidString) {
                    area.posted += 1
                }
                if let verdict = sample.verdicts[rec.id] {
                    area.investigated += 1
                    report.investigated += 1
                    switch verdict {
                    case .confirmed: area.confirmed += 1
                    case .refuted: area.refuted += 1
                    case .needsHuman: area.needsHuman += 1
                    }
                }
                areas[rec.type] = area
            }
            tiers[tierKey] = tier

            if let outcomes = sample.outcomes {
                report.incremental.reviews += 1
                report.incremental.addressed += outcomes.addressed
                report.incremental.stillOpen += outcomes.stillOpen
                report.incremental.obsolete += outcomes.obsolete
                report.incremental.newFindings += outcomes.newFindings
            }
        }

        report.authorOutcomes = AuthorOutcomeCalibration.build(from: samples.filter(providerFilter.includes))
        report.repositories = repos.count
        report.areas = areas.values.sorted { $0.findings != $1.findings ? $0.findings > $1.findings : $0.type.rawValue < $1.type.rawValue }
        report.repositoryBreakdowns = repositoryBreakdowns.values.sorted { $0.repoPath.localizedStandardCompare($1.repoPath) == .orderedAscending }
        let tierOrder = ReviewTier.allCases.map(\.rawValue) + ["untiered"]
        report.tiers = tiers.values.sorted { (tierOrder.firstIndex(of: $0.tier) ?? 99) < (tierOrder.firstIndex(of: $1.tier) ?? 99) }
        return report
    }
}

// MARK: - Loader

/// Reads every review's files into samples. File I/O only, no agents.
enum CalibrationLoader {
    /// Model aliases as saved in the pack; empty means the CLI default
    static func modelLabels(from pack: ReviewContextPack?) -> [String] {
        guard let pack else { return [] }
        let labels = pack.agents
            .filter { !$0.label.hasPrefix("Previous · ") }
            .map { $0.model.isEmpty ? "default" : $0.model }
        return Array(Set(labels)).sorted()
    }

    /// Build one sample from a review entry and its sidecar files
    static func sample(for review: ReviewedPR, store: ReviewedPRStore) -> ReviewSample {
        let content = (try? String(contentsOf: store.reviewFilePath(for: review), encoding: .utf8)) ?? ""
        let recommendations = RecommendationParser.parse(from: content)
        let pack = store.contextPack(for: review)
        let verdicts = store.investigations(for: review).mapValues(\.verdict)
        let provider = review.providerType ?? pack?.providerType
        let ledgerEntry = ReviewLedgerEntry(review: review, findingCount: recommendations.count, tier: pack?.tier, providerType: provider)
        return ReviewSample(
            id: review.id,
            provider: provider,
            reviewedAt: review.reviewedAt,
            repoPath: review.repoPath,
            tier: pack?.tier,
            models: modelLabels(from: pack),
            usage: review.usage,
            recommendations: recommendations,
            postedIds: Set(review.postedRecommendationIds),
            verdicts: verdicts,
            outcomes: review.findingOutcomes,
            ledgerEntry: ledgerEntry,
            authorOutcomes: authorOutcomes(for: review, store: store)
        )
    }

    /// Outcomes count only once the PR settled; an open PR's answers can still change
    static func authorOutcomes(for review: ReviewedPR, store: ReviewedPRStore) -> [UUID: PostedFindingOutcome.Label] {
        guard let saved = store.postedFindingOutcomes(for: review), saved.prState != .open else { return [:] }
        return Dictionary(saved.outcomes.map { ($0.findingId, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    /// Samples for reviews since a date (nil for all), newest first
    @MainActor
    static func samples(store: ReviewedPRStore, since: Date?) async -> [ReviewSample] {
        let reviews = store.reviewedPRs.filter { review in
            guard let since else { return true }
            return review.reviewedAt >= since
        }
        let repositories = ConfigurationStore.shared.repositories
        let exportPassword = ExportEncryptionSession.shared.password
        return await Task.detached(priority: .utility) {
            var samples = reviews.map { sample(for: $0, store: store) }
            let knownIds = Set(reviews.map(\.id))
            // The ledger read can run git to check an encrypted archive; the export worker's queue owns that
            let ledger = await GitExportWorker.shared.ledger(repositories: repositories, password: exportPassword)
            let ledgerOnly = ledger.filter { entry in
                !knownIds.contains(entry.id) && (since.map { entry.reviewedAt >= $0 } ?? true)
            }
            samples.append(contentsOf: ledgerOnly.map { entry in
                ReviewSample(
                    id: entry.id,
                    provider: entry.providerType,
                    reviewedAt: entry.reviewedAt,
                    repoPath: entry.repoPath,
                    tier: entry.tier,
                    models: entry.models,
                    usage: entry.usage,
                    recommendations: [],
                    postedIds: [],
                    verdicts: [:],
                    outcomes: nil,
                    ledgerEntry: entry
                )
            })
            return samples
        }.value
    }
}
