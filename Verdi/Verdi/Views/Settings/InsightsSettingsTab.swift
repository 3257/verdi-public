import SwiftUI

/// Which areas and tiers earn their budget, from the reviews already on disk
struct InsightsSettingsTab: View {
    enum Range: String, CaseIterable, Identifiable {
        case month = "30 days"
        case quarter = "90 days"
        case all = "All time"
        var id: String { rawValue }
        var since: Date? {
            switch self {
            case .month: Calendar.current.date(byAdding: .day, value: -30, to: Date())
            case .quarter: Calendar.current.date(byAdding: .day, value: -90, to: Date())
            case .all: nil
            }
        }
    }

    @State private var store = ReviewedPRStore.shared
    @State private var range: Range = .quarter
    @State private var providerFilter: CalibrationProviderFilter = .all
    @State private var samples: [ReviewSample] = []
    @State private var report: CalibrationReport?
    @State private var isLoading = false

    var body: some View {
        Form {
            Section {
                HStack {
                    SettingsPicker("Period", selection: $range) {
                        ForEach(Range.allCases) { SettingsSearchableText($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 280)
                    SettingsPicker("Provider", selection: $providerFilter) {
                        ForEach(CalibrationProviderFilter.allCases) { option in
                            SettingsSearchableText(option.label).tag(option)
                        }
                    }
                    .frame(width: 190)
                    Spacer()
                    if isLoading { ProgressView().controlSize(.small) }
                    SettingsButton("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                        .controlSize(.small)
                }
            }
            .id("insights.top")
            .settingsSearchSection("insights.top")

            Group {
                if let report {
                    if report.reviews == 0 {
                        Section {
                            SettingsSearchableText("No reviews in this period. Run a few reviews and come back; the report reads what they leave on disk.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        OverviewSection(report: report)
                        if report.areas.isEmpty && report.findings > 0 {
                            Section {
                                SettingsSearchableText("Finding types and investigation details are on the machine with the review documents. This ledger keeps only aggregate counts, usage, and review metadata.")
                                    .foregroundStyle(.secondary)
                            } header: {
                                SettingsLabel("Finding detail", systemImage: "doc.text.magnifyingglass")
                            }
                        } else {
                            AreasSection(areas: report.areas)
                        }
                        TiersSection(tiers: report.tiers)
                        RepositoriesSection(repositories: report.repositoryBreakdowns)
                        AuthorOutcomesSection(outcomes: report.authorOutcomes, store: store) { await load() }
                        if report.incremental.reviews > 0 {
                            IncrementalSection(incremental: report.incremental)
                        }
                    }
                }
            }
            .settingsSearchSection("insights.top")

            ReviewMemorySection()
                .id("insights.memory")
                .settingsSearchSection("insights.memory")
        }
        .formStyle(.grouped)
        .task(id: range) { await load() }
        .onChange(of: providerFilter) { _, value in
            report = CalibrationReport.build(from: samples, providerFilter: value)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        samples = await CalibrationLoader.samples(store: store, since: range.since)
        report = CalibrationReport.build(from: samples, providerFilter: providerFilter)
    }
}

private struct RepositoriesSection: View {
    let repositories: [RepositoryCalibration]

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    Header("Repository"); Header("Reviews"); Header("Cost"); Header("Findings"); Header("Posted")
                }
                Divider()
                ForEach(repositories) { repository in
                    GridRow {
                        SettingsSearchableText(repository.repoPath).textSelection(.enabled)
                        SettingsSearchableText("\(repository.reviews)")
                        SettingsSearchableText(Money.format(repository.totalCost))
                        SettingsSearchableText("\(repository.findings)")
                        SettingsSearchableText("\(repository.posted) (\(Percent.format(repository.postedRate)))")
                    }
                    .font(AppTypography.font(.callout))
                }
            }
        } header: {
            SettingsLabel("By repository", systemImage: "folder")
        } footer: {
            SettingsSearchableText("All values use the selected provider and period. Records without a saved provider appear under Unknown provider.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Sections

private struct OverviewSection: View {
    let report: CalibrationReport

    /// Older reviews saved no finding count; saying so keeps their posted findings out of the rates honestly
    static func unknownCountNote(_ report: CalibrationReport) -> String {
        guard report.reviewsWithoutFindingCount > 0 else { return "" }
        return " \(report.reviewsWithoutFindingCount) older reviews saved no finding count: their "
            + "\(report.postedWithoutFindingCount) posted findings count toward cost per posted finding, "
            + "not toward the rates."
    }

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow {
                    Stat("Reviews", "\(report.reviews)")
                    Stat("Repositories", "\(report.repositories)")
                    Stat("Total cost", Money.format(report.totalCost))
                    Stat("Per review", Money.format(report.averageCostPerReview))
                }
                GridRow {
                    Stat("Findings", "\(report.findings)")
                    Stat("Posted", "\(report.posted) (\(Percent.format(report.postedRate)))")
                    Stat("Investigated", "\(report.investigated)")
                    Stat("Per posted finding", report.costPerPostedFinding.map(Money.format) ?? "–")
                }
                GridRow {
                    Stat("Rejected", "\(report.rejected)")
                    Stat("Carried", "\(report.carried)")
                }
            }
        } header: {
            SettingsLabel("Overview", systemImage: "chart.bar.doc.horizontal")
        } footer: {
            if let since = report.since {
                SettingsSearchableText("Since \(since.formatted(date: .abbreviated, time: .omitted)). Cost per posted finding is the number to watch: it is what a review that changed something actually cost."
                                       + Self.unknownCountNote(report))
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct AreasSection: View {
    let areas: [AreaCalibration]

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    Header("Area"); Header("Findings"); Header("Posted"); Header("Investigated"); Header("Confirmed / refuted / human"); Header("Precision")
                }
                Divider()
                ForEach(areas) { area in
                    GridRow {
                        SettingsLabel(area.type.rawValue.capitalized, systemImage: area.type.icon)
                        SettingsSearchableText("\(area.findings)")
                            .help(severityBreakdown(area))
                        SettingsSearchableText("\(area.posted) (\(Percent.format(area.postedRate)))")
                        SettingsSearchableText("\(area.investigated)")
                        SettingsSearchableText("\(area.confirmed) / \(area.refuted) / \(area.needsHuman)")
                        SettingsSearchableText(area.precision.map(Percent.format) ?? "–")
                            .foregroundStyle(precisionTint(area.precision))
                    }
                    .font(AppTypography.font(.callout))
                }
            }
        } header: {
            SettingsLabel("By area", systemImage: "square.grid.2x2")
        } footer: {
            SettingsSearchableText("Posted means you approved and sent the finding. Precision is confirmed over confirmed plus refuted among investigated findings. An area with many findings, few posted and low precision is a candidate for a cheaper model or a narrower prompt.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    private func severityBreakdown(_ area: AreaCalibration) -> String {
        RecommendationSeverity.allCases
            .compactMap { severity in area.bySeverity[severity].map { "\(severity.rawValue): \($0)" } }
            .joined(separator: ", ")
    }

    private func precisionTint(_ value: Double?) -> Color {
        guard let value else { return .secondary }
        return value >= 0.7 ? Color.appSuccess : value >= 0.4 ? Color.appWarning : Color.appError
    }
}

private struct TiersSection: View {
    let tiers: [TierCalibration]

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    Header("Tier"); Header("Reviews"); Header("Avg cost"); Header("Avg tokens"); Header("Avg turns"); Header("Findings / review"); Header("Posted"); Header("Models")
                }
                Divider()
                ForEach(tiers) { tier in
                    GridRow {
                        SettingsSearchableText(ReviewTier(rawValue: tier.tier)?.displayName ?? tier.tier.capitalized)
                        SettingsSearchableText("\(tier.reviews)")
                        SettingsSearchableText(Money.format(tier.averageCost))
                        SettingsSearchableText(ReviewUsage.formatTokens(tier.averageTokens))
                        SettingsSearchableText(tier.averageTurns.formatted(.number.precision(.fractionLength(0))))
                        SettingsSearchableText(tier.averageFindings.formatted(.number.precision(.fractionLength(1))))
                        SettingsSearchableText("\(tier.posted)")
                        SettingsSearchableText(tier.modelMix)
                            .lineLimit(1)
                            .help(tier.modelMix)
                    }
                    .font(AppTypography.font(.callout))
                }
            }
        } header: {
            SettingsLabel("By tier", systemImage: "square.stack.3d.up")
        } footer: {
            SettingsSearchableText("Average cost per tier is the number the tier boundaries and budgets should be judged by. Models are the aliases the agents ran on; \"default\" is the CLI default.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

private struct IncrementalSection: View {
    let incremental: IncrementalCalibration

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow {
                    Stat("Re-reviews", "\(incremental.reviews)")
                    Stat("Addressed", "\(incremental.addressed) (\(Percent.format(incremental.addressedRate)))")
                    Stat("Still open", "\(incremental.stillOpen)")
                    Stat("Obsolete", "\(incremental.obsolete)")
                    Stat("New", "\(incremental.newFindings)")
                }
            }
        } header: {
            SettingsLabel("Follow-up commits", systemImage: "plus.forwardslash.minus")
        } footer: {
            SettingsSearchableText("How earlier findings fared once new commits arrived. A high addressed rate means the findings were worth posting.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Review Memory

/// What the next review of a repository will be told about this team's habits
private struct ReviewMemorySection: View {
    @State private var feedback = FeedbackStore.shared
    @State private var configStore = ConfigurationStore.shared
    @State private var repoPath: String = ""
    @State private var outcomes: [UUID: PostedFindingOutcome] = [:]

    /// Exactly what the next review prompt receives: the aggregated memory plus the recent rejections list
    private var previousRepoPaths: [String] {
        configStore.repository(forPath: repoPath)?.previousRepoPaths ?? []
    }

    private var promptText: String? {
        feedback.feedbackPromptSection(repoPath: repoPath.isEmpty ? nil : repoPath, previousRepoPaths: previousRepoPaths, outcomes: outcomes)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What is recorded per type, including types still below the two-entry threshold
    private var recordedSoFar: String {
        var counts: [String: (posted: Int, rejected: Int)] = [:]
        let scope = ReviewMemory.scope(repoPath: repoPath.isEmpty ? nil : repoPath, previousRepoPaths: previousRepoPaths, accepted: feedback.acceptedRecommendations, rejected: feedback.rejectedRecommendations)
        for a in scope.accepted { counts[a.recommendation.type.rawValue, default: (0, 0)].posted += 1 }
        for r in scope.rejected { counts[r.originalRecommendation.type.rawValue, default: (0, 0)].rejected += 1 }
        return counts.sorted { $0.key < $1.key }.map { type, c in
            var parts: [String] = []
            if c.posted > 0 { parts.append("\(c.posted) posted") }
            if c.rejected > 0 { parts.append("\(c.rejected) rejected") }
            let below = c.posted < ReviewMemory.minimumCount && c.rejected < ReviewMemory.minimumCount
            return "\(type): \(parts.joined(separator: ", "))" + (below ? " (in the memory section after \(ReviewMemory.minimumCount))" : "")
        }.joined(separator: " · ")
    }

    var body: some View {
        Section {
            HStack {
                SettingsPicker("Repository", selection: $repoPath) {
                    SettingsSearchableText("All repositories").tag("")
                    ForEach(configStore.enabledRepositories, id: \.repoPath) { repo in
                        SettingsSearchableText(repo.displayName).tag(repo.repoPath)
                    }
                }
                .frame(maxWidth: 320)
                .accessibilityIdentifier("review-memory-repository-picker")
                Spacer()
                SettingsSearchableText("\(feedback.liveAcceptedRecommendations.count) posted · \(feedback.liveRejectedRecommendations.count) rejected")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            if !recordedSoFar.isEmpty {
                SettingsSearchableText("Recorded: \(recordedSoFar)")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let promptText {
                SettingsSearchableText(promptText)
                    .font(AppTypography.font(.caption).monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SettingsSearchableText("Nothing yet. Post or reject a few findings and the next review will be told what this team acts on and what it ignores.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                SettingsButton("Clear posted history") { feedback.clearAcceptances() }
                    .controlSize(.small)
                    .disabled(feedback.liveAcceptedRecommendations.isEmpty)
                SettingsButton("Clear rejections") { feedback.clearAll() }
                    .controlSize(.small)
                    .disabled(feedback.liveRejectedRecommendations.isEmpty)
            }
        } header: {
            // "all time": this block is not limited to the period above, so its counts read
            // as a contradiction beside "No reviews in this period"
            SettingsLabel("Review memory, all time", systemImage: "brain")
                .task { outcomes = await PostedFindingOutcomeIndex.load(store: ReviewedPRStore.shared) }
        } footer: {
            SettingsSearchableText("This is the exact text every review prompt for the repository receives (or across repositories when it has no history of its own). The aggregated \"acts on / ignores\" section needs at least two entries per type, so a single click does not steer the agent; the five most recent rejections are always listed underneath, reasons included.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Bits

private struct Stat: View {
    let title: String
    let value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsSearchableText(title).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            SettingsSearchableText(value).font(AppTypography.font(.callout).monospacedDigit())
        }
    }
}

private struct Header: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        SettingsSearchableText(text).font(AppTypography.font(.caption).bold()).foregroundStyle(.secondary)
    }
}

enum Money {
    static func format(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(2)).locale(Locale(identifier: "en_US")))
    }
}

enum Percent {
    static func format(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))
    }
}
