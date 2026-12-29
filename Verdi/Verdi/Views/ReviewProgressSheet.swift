import SwiftUI
import AppKit
import SessionReplayKit

// MARK: - Review Progress Sheet

struct ReviewProgressSheet: View {
    let progress: ReviewInProgress
    var store: ReviewedPRStore?
    /// True only when presented as a sheet. In the detail column there is nothing to close and a
    /// minimum size would force the column wider than the window.
    var isSheet: Bool = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { bounds in
            VStack(alignment: .leading, spacing: 0) {
            // Header
            AppSheetHeader(title: progress.isComplete ? "Review finished" : "Reviewing PR #\(progress.prNumber)", subtitle: progress.prTitle) {
                AppOperationStatusView(state: progress.operationState)
                if !progress.isComplete {
                    Button("Stop", systemImage: "stop.circle", role: .destructive) {
                        ReviewProcessRegistry.shared.cancel(prNumber: progress.prNumber, repoPath: progress.repoPath)
                    }.buttonStyle(.bordered).help("Stop this review and its provider processes")
                }
                if isSheet {
                    Button("Done") {
                        if progress.isComplete { store?.dismissReview(prNumber: progress.prNumber, repoPath: progress.repoPath) }
                        dismiss()
                    }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                } else if progress.isComplete {
                    Button("Dismiss") { store?.dismissReview(prNumber: progress.prNumber, repoPath: progress.repoPath) }
                        .buttonStyle(.bordered)
                }
            }
            // The log below is the only vertically flexible region. Give the controls their
            // intrinsic height first so a long, auto-scrolling log cannot push them above the
            // visible bounds of a NavigationSplitView detail column.
            .layoutPriority(2)
            .accessibilityIdentifier("review-progress-header")

            Divider()
                .layoutPriority(2)

            // Error message if failed
            if let error = progress.error {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.appError)
                    Text("Review failed: \(error)")
                        .foregroundStyle(Color.appError)
                    Spacer(minLength: 8)
                    if progress.canReviewWithBroaderInstructions, store != nil {
                        Button("Retry review") {
                            retryReview()
                        }
                        .buttonStyle(.bordered)
                        .help("Retry this review. Codex will use its project and global AGENTS.md scope; the saved scope setting will not change.")
                    }
                }
                .padding()
                .background(Color.appError.opacity(0.1))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(2)
            }

            if progress.reviewedWithoutLocalClone {
                LocalCloneNotice(repoPath: progress.repoPath)
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .layoutPriority(2)
            }

            // Phase, elapsed time, and per-agent state
            VStack(alignment: .leading, spacing: 8) {
                ReviewPhaseLine(progress: progress)
                ReviewActivityLine(progress: progress)
                ReviewUsageLine(usage: progress.totalUsage)
                ReviewAgentChips(progress: progress)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)
            .accessibilityIdentifier("review-progress-summary")

            Divider()
                .layoutPriority(2)

            // Coloured, auto-scrolling log
            ReviewLogView(entries: progress.entries)
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .layoutPriority(-1)
                .clipped()
                .accessibilityIdentifier("review-progress-log")
            }
            // NavigationSplitView can propose less height than this stack's ideal height. An
            // explicit frame with top alignment keeps the controls on screen and lets the
            // flexible log absorb the remaining space instead of centering the overflow.
            .frame(width: bounds.size.width, height: bounds.size.height, alignment: .topLeading)
            .clipped()
        }
        .frame(minWidth: isSheet ? 600 : nil, minHeight: isSheet ? 400 : nil)
    }

    /// Retries a previously failed review; Codex's supported instruction scope is applied automatically.
    private func retryReview() {
        guard let store else { return }
        HeadlessPRReview.reviewPR(
            prURL: progress.prURL,
            prNumber: progress.prNumber,
            prTitle: progress.prTitle,
            author: progress.author,
            repoPath: progress.repoPath,
            store: store,
            oversizedPolicy: .allow,
            readinessPolicy: .allow,
            effortOverride: progress.effortOverride,
            presetId: progress.presetId,
        )
    }
}

// MARK: - Without a local clone

/// Says that a review ran without a local clone and offers the clone flow from first-run setup.
/// The clone belongs to this view: leaving the view cancels it, as leaving setup does.
struct LocalCloneNotice: View {
    let repoPath: String
    var configStore = ConfigurationStore.shared
    @Environment(\.localCloneReadiness) private var readiness
    @State private var cloneState: AppOperationState?
    @State private var cloneTask: Task<Void, Never>?

    private var repository: ConfiguredRepository? {
        configStore.repositories.first { $0.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame }
    }

    /// The configured repository while it has no clone and no clone is running or done
    private var cloneable: ConfiguredRepository? {
        guard let repository, repository.localPath?.isEmpty != false else { return nil }
        switch cloneState {
        case nil, .failed: return repository
        case .running, .completed, .cancelled: return nil
        }
    }

    var body: some View {
        let cloneable = cloneable
        VStack(alignment: .leading, spacing: AppSpacing.control) {
            AppMessageBanner(message: ReviewCodeContext.withoutLocalCloneNotice, tone: .warning,
                             actionTitle: cloneable == nil ? nil : "Clone Locally…",
                             action: cloneable.map { repository in { startClone(repository) } })
            if let cloneState {
                AppOperationStatusView(state: cloneState)
            }
        }
        // AppKit measures navigation columns at zero width; wrapping text measured there reports a
        // huge minimum height. A floor on the width keeps the banner's height bounded.
        .frame(minWidth: 320, alignment: .leading)
        .accessibilityIdentifier("review-without-local-clone")
        .onDisappear { cloneTask?.cancel() }
    }

    private func startClone(_ repository: ConfiguredRepository) {
        guard let destination = readiness.chooseCloneDestination(repository.repoPath) else { return }
        cloneTask?.cancel()
        cloneState = .running("Cloning \(repository.repoPath)…")
        cloneTask = Task { @MainActor in
            do {
                let path = try await readiness.cloneRepository(repository.repoPath, destination)
                guard !Task.isCancelled else { return }
                // Re-read the repository: its settings may have changed during a long clone
                if var latest = configStore.repositories.first(where: { $0.id == repository.id }) {
                    latest.localPath = path.path
                    configStore.updateRepository(latest)
                }
                cloneState = .completed("Local clone ready. The next review uses it.")
            } catch {
                guard !Task.isCancelled else { return }
                cloneState = .failed((error as? LocalizedError)?.errorDescription
                    ?? "Clone failed. Check GitHub access and try again.")
            }
        }
    }
}

private struct LocalCloneReadinessKey: EnvironmentKey {
    static let defaultValue = FirstRunSetupReadiness.live
}

extension EnvironmentValues {
    /// Folder picker and `gh repo clone` behind "Clone Locally…"; the fixture app supplies offline doubles
    var localCloneReadiness: FirstRunSetupReadiness {
        get { self[LocalCloneReadinessKey.self] }
        set { self[LocalCloneReadinessKey.self] = newValue }
    }
}

// MARK: - Saved effort

/// One live activity sheet for a selected-finding verification session.
struct BundleVerificationProgressSheet: View {
    let progress: InvestigationProgress
    let onStop: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSheetHeader(title: progress.isBundled ? "Selected verification" : "Finding verification",
                           subtitle: "One session checking \(progress.findingTitles.count) findings") {
                if progress.isRunning {
                    Button("Stop", systemImage: "stop.circle", role: .destructive, action: onStop)
                        .buttonStyle(.bordered).help("Stop the entire verification session")
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                    .accessibilityIdentifier("verification-details-done")
            }

            Divider()

            AppSheetBody {
                    FlowLayout(spacing: 6) {
                        TimelineView(.periodic(from: progress.startedAt, by: 1)) { timeline in
                            let seconds = max(0, Int((progress.finishedAt ?? timeline.date).timeIntervalSince(progress.startedAt)))
                            AppStatusBadge(label: "\(seconds / 60)m \(seconds % 60)s elapsed", tone: .action, monospaced: true)
                        }
                        AppStatusBadge(label: progress.toolCountKnown ? "\(progress.toolCalls) tool calls · 1 session" : "Tool count unavailable · 1 session", tone: .neutral, monospaced: true)
                        if let usage = progress.usage {
                            AppStatusBadge(label: usage.shortSummary, tone: .success, monospaced: true)
                        }
                    }
                    Text(progress.modelLabel).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    AppOperationStatusView(state: progress.operationState)
                    if let warning = progress.warning {
                        AppMessageBanner(message: warning, tone: .warning)
                    }
                    if let error = progress.historySaveError {
                        AppMessageBanner(message: error, tone: .destructive)
                    }
                    DisclosureGroup("Findings being checked (\(progress.findingTitles.count))") {
                        ForEach(Array(progress.findingTitles.enumerated()), id: \.offset) { index, title in
                            Text("\(index + 1). \(title)")
                                .font(AppTypography.font(.caption))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    // Named here: macOS 27 reports a DisclosureGroup's triangle with no label,
                    // so assistive tools and UI tests could not tell the two groups apart.
                    .accessibilityLabel("Findings being checked (\(progress.findingTitles.count))")
                    .accessibilityIdentifier("verification-findings-checked")
                    if !progress.savedResults.isEmpty {
                        DisclosureGroup("Saved verdicts (\(progress.savedResults.count))") {
                            ForEach(progress.savedResults, id: \.recommendationId) { result in
                                VStack(alignment: .leading, spacing: 4) {
                                    AppStatusBadge(label: result.verdict.displayName, tone: .neutral)
                                    Text(result.summary).font(AppTypography.font(.caption))
                                    Text(result.evidence).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                                }
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .accessibilityLabel("Saved verdicts (\(progress.savedResults.count))")
                        .accessibilityIdentifier("verification-saved-verdicts")
                    }
            }

            Divider()
            ReviewLogView(entries: progress.entries, autoScroll: progress.isRunning)
                .padding(8)
                .frame(height: 160)
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 560, idealHeight: 640, maxHeight: 800, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bundle-verification-effort")
    }
}

/// History is loaded independently of the current per-finding verdicts.
struct VerificationHistorySheet: View {
    let review: ReviewedPR
    let store: ReviewedPRStore
    @Environment(\.dismiss) private var dismiss
    @State private var center = InvestigationCenter.shared
    @State private var runs: [VerificationRunRecord] = []
    @State private var mirrored: [VerificationRunSummary] = []
    @State private var selectedRun: InvestigationProgress?
    @State private var isLoading = true

    private var revision: Int { center.historyRevisionByReview[review.id] ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSheetHeader(title: "Verification history", subtitle: "PR #\(review.prNumber) · \(review.repoPath)") {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                    .accessibilityIdentifier("verification-history-done")
            }
            Divider()
            if isLoading {
                AppLoadingStateView(label: "Loading verification history…")
            } else if runs.isEmpty && mirrored.isEmpty {
                ContentUnavailableView("No saved verification runs yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("New checks retain their own verdicts, usage and activity. Older overwritten results cannot be recovered."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(runs) { run in
                            VStack(alignment: .leading, spacing: 8) {
                                summaryRow(VerificationRunSummary(run))
                                Button("Details", systemImage: "chart.bar.doc.horizontal") {
                                    selectedRun = center.progress.values.first { $0.id == run.id && $0.isRunning }
                                        ?? InvestigationProgress(saved: run)
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .accessibilityIdentifier("verification-run-details-\(run.id.uuidString)")
                                if run.legacy {
                                    Text("Recovered older result; detailed activity was not recorded.")
                                        .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                                }
                            }
                            .padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.appControlBackground).clipShape(.rect(cornerRadius: AppCornerRadius.card))
                        }
                        ForEach(mirrored.filter { summary in !runs.contains(where: { $0.id == summary.id }) }) { summary in
                            VStack(alignment: .leading, spacing: 8) {
                                summaryRow(summary)
                                Text("Metadata from the notes mirror. Detailed evidence and activity remain on the originating machine.")
                                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                            }
                            .padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.appControlBackground).clipShape(.rect(cornerRadius: AppCornerRadius.card))
                        }
                    }.padding()
                }
                .accessibilityIdentifier("verification-history-scroll")
            }
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 560, idealHeight: 600, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("verification-history-sheet")
        .task(id: revision) {
            let directory = VerificationRunRecord.directory(forReviewFile: store.reviewFilePath(for: review))
            let template = InvestigationProgress()
            template.reviewedSHA = review.commitSha
            runs = await VerificationRunArchive.shared.load(
                in: directory, legacyTemplate: template.record(for: review),
                previousResults: Array(store.investigations(for: review).values)
            )
            let repositories = ConfigurationStore.shared.repositories
            let exportPassword = ExportEncryptionSession.shared.password
            var configuration = ReviewExportConfiguration.current()
            // Browsing history must not prompt for Keychain access. Unlock archives in Settings.
            configuration.usesSessionPassword = false
            configuration.password = exportPassword
            let summaries = (try? await ReviewExportContext.$configuration.withValue(configuration) {
                try await GitExportWorker.shared.verificationSummaries(repositories: repositories, password: exportPassword)
            }) ?? []
            guard !Task.isCancelled else { return }
            mirrored = summaries.filter { $0.reviewID == review.id }
            isLoading = false
        }
        .sheet(item: $selectedRun) { progress in
            BundleVerificationProgressSheet(progress: progress) {
                if let leader = progress.processRecommendationID {
                    ReviewProcessRegistry.shared.cancel(
                        prNumber: InvestigationCenter.processNumber(prNumber: review.prNumber, recommendationId: leader),
                        repoPath: review.repoPath
                    )
                }
            }
        }
    }

    private func summaryRow(_ run: VerificationRunSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(run.isBundled ? "Bundle · \(run.findingIDs.count) findings" : "Individual check")
                    .font(AppTypography.font(.subheadline).weight(.semibold))
                Spacer()
                Text(run.startedAt, format: .dateTime.day().month().hour().minute())
                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 6) {
                AppStatusBadge(label: run.outcome == .running
                               ? (center.progress.values.contains { $0.id == run.id && $0.isRunning } ? "Running" : "Incomplete checkpoint")
                               : run.outcome.rawValue.capitalized, tone: .neutral)
                if let usage = run.usage { AppStatusBadge(label: usage.shortSummary, tone: .success, monospaced: true) }
                if let calls = run.toolCalls { AppStatusBadge(label: "\(calls) tool calls", tone: .neutral) }
                if let budget = run.requestedToolBudget { AppStatusBadge(label: "\(budget) requested tool budget", tone: .neutral) }
                if let end = run.finishedAt {
                    AppStatusBadge(label: "\(max(0, Int(end.timeIntervalSince(run.startedAt))))s", tone: .action)
                }
                ForEach([InvestigationVerdict.confirmed, .refuted, .needsHuman], id: \.rawValue) { verdict in
                    let count = run.verdicts.values.filter { $0 == verdict }.count
                    if count > 0 { AppStatusBadge(label: "\(count) \(verdict.displayName.lowercased())", tone: .neutral) }
                }
            }
            Text(run.modelLabel).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            if let warning = run.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(Color.appWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let sha = run.reviewedSHA {
                Text("Reviewed commit \(sha.prefix(7))").font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            }
        }
    }
}

/// The completed-review counterpart to `ReviewProgressSheet`. Unlike the live object this reads
/// only the immutable snapshot saved with the review, so it remains useful after dismissal.
struct SavedReviewEffortSheet: View {
    let effort: ReviewEffortRecord
    let usage: ReviewUsage?
    @Environment(\.dismiss) private var dismiss

    private var durationLabel: String {
        let seconds = max(0, Int(effort.duration.rounded()))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m \(seconds % 60)s" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }

    private var logEntries: [ReviewLogEntry] {
        effort.logEntries.map { entry in
            let kind: ReviewLogEntry.Kind
            switch entry.kind {
            case .phase: kind = .phase
            case .narration: kind = .narration
            case .toolCall: kind = .toolCall("Saved")
            case .agentStarted: kind = .agentStarted
            case .agentFinished: kind = .agentFinished
            case .failure: kind = .failure
            case .status: kind = .status
            }
            return ReviewLogEntry(id: entry.id, kind: kind, area: entry.area, text: entry.text)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSheetHeader(title: "Review effort", subtitle: "Saved from the live review when it completed") {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                FlowLayout(spacing: 6) {
                    AppStatusBadge(label: "\(durationLabel) elapsed", tone: .action, monospaced: true)
                    AppStatusBadge(label: effort.configuredEffort, tone: .neutral)
                    AppStatusBadge(label: effort.activitySummary, tone: .neutral, monospaced: true)
                    if let usage {
                        AppStatusBadge(label: usage.shortSummary, tone: .success, monospaced: true)
                    }
                }

                if !effort.agents.isEmpty {
                    Text("Agent work")
                        .font(AppTypography.font(.subheadline).weight(.semibold))
                    FlowLayout(spacing: 6) {
                        ForEach(effort.agents) { agent in
                            SavedEffortAgentChip(agent: agent)
                        }
                    }
                }
            }
            .padding()

            Divider()

            if logEntries.isEmpty {
                ContentUnavailableView("No saved progress log", systemImage: "text.alignleft")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ReviewLogView(entries: logEntries, autoScroll: false)
                    .padding(8)
            }
        }
        .frame(minWidth: 700, minHeight: 560)
        .accessibilityIdentifier("saved-review-effort")
    }
}

private struct SavedEffortAgentChip: View {
    let agent: ReviewEffortRecord.Agent

    private var tone: AppStatusTone {
        switch agent.outcome {
        case .completed: .success
        case .failed: .destructive
        case .incomplete: .warning
        }
    }

    private var label: String {
        switch agent.outcome {
        case .completed:
            return "\(agent.area.displayName) · \(agent.recommendationCount ?? 0) findings"
        case .failed:
            return "\(agent.area.displayName) · failed"
        case .incomplete:
            return "\(agent.area.displayName) · incomplete"
        }
    }

    var body: some View {
        AppStatusBadge(label: label, tone: tone)
            .help(agent.failureMessage ?? agent.usage?.summary ?? label)
    }
}
