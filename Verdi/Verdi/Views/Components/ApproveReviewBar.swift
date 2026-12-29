import SwiftUI

/// Approve the PR when there is nothing to post: a review with no findings, or one where none is
/// selected. A quiet control: the screen's prominent action stays Post Selected when findings are
/// selected. Approval is outward-facing, so it always asks first, and a PR you wrote cannot be
/// approved by you, which GitHub refuses, so the button is not offered then.
/// Nothing to post is not the same as nothing wrong: a finding held back because it repeats a
/// comment, a posted finding, or an unresolved thread the agents did not clear still stands, so the
/// bar says so before Approve is offered.
struct ApproveReviewBar: View {
    let reviewId: UUID
    let store: ReviewedPRStore
    /// Findings not offered for posting because they repeat a comment already on the PR
    var repeatedFindings: [ApprovalConcerns.Repeated] = []
    /// Findings already posted to GitHub that this review still reports
    var postedFindings: [PRRecommendation] = []
    var transport: ReviewApproval.Transport?
    /// Opens the diff at a thread's or a finding's place, from the concerns sheet
    var onShowInDiff: ((String, Int?) -> Void)?
    /// Brings a finding into view in the list, from the concerns sheet
    var onShowFinding: ((UUID) -> Void)?

    /// The account that would post, compared with the PR's author; nil until resolved
    @State private var posterLogin: String?
    @State private var didResolvePoster = false
    /// One sheet at a time: two `.sheet` modifiers on one view collide on macOS
    @State private var sheet: BarSheet?
    @State private var isPosting = false
    @State private var errorMessage: String?
    /// The account's approval on GitHub, however it was given; read, never saved as a Verdi post
    @State private var githubApproval: ReviewApproval.GitHubApproval?

    /// Known to be the PR's own author; until the account is known the button shows, disabled
    private var isOwnPR: Bool {
        guard didResolvePoster, let review = store.review(withId: reviewId) else { return false }
        return !GitHubService.canApprove(author: review.author, posterLogin: posterLogin)
    }

    var body: some View {
        if let review = store.review(withId: reviewId) {
            content(review)
                .task(id: review.repoPath) {
                    // Off the main actor: the router's first call per process shells out to gh
                    posterLogin = await Task.detached(priority: .utility) { [repoPath = review.repoPath] in
                        GitHubAccountRouter.account(forRepoPath: repoPath) ?? GitHubIdentityStore.current()?.login
                    }.value
                    didResolvePoster = true
                    await lookUpGitHubApproval(review)
                }
        }
    }

    private enum BarSheet: String, Identifiable {
        case confirmation, concerns
        var id: String { rawValue }
    }

    private func content(_ review: ReviewedPR) -> some View {
        let standing = Self.standing(of: review, repeatedFindings: repeatedFindings.count,
                                     postedFindings: postedFindings.count)
        let concerns = ApprovalConcerns.build(review: review, repeated: repeatedFindings, posted: postedFindings)
        return VStack(alignment: .leading, spacing: 6) {
            // Side by side the status wrapped to four narrow lines beside the buttons, so when
            // one line does not fit, the status takes its own row above them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    status(review, standing: standing)
                    Spacer(minLength: 8)
                    actions(review, hasConcerns: !concerns.isEmpty)
                }
                VStack(alignment: .leading, spacing: 6) {
                    // Bounded, and not fixed in height: AppKit probes the column at zero width,
                    // where a text free to wrap made the deck's minimum height enormous.
                    status(review, standing: standing)
                        .lineLimit(3)
                    HStack(spacing: 8) {
                        Spacer(minLength: 8)
                        actions(review, hasConcerns: !concerns.isEmpty)
                    }
                }
            }
            .font(AppTypography.font(.callout))
            if !isOwnPR && !ReviewApproval.approvedFromVerdi(review) && Self.settledNote(review.fate) == nil {
                threadCheckRow(review, unchecked: standing.threadsUnchecked)
            }
            if let errorMessage {
                AppMessageBanner(message: errorMessage, tone: .destructive)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.appControlBackground, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("approve-review-bar")
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .confirmation:
                ApproveReviewSheet(review: review, standing: standing) { comment in
                    Task { await approve(review, comment: comment) }
                }
            case .concerns:
                ApprovalConcernsSheet(review: review, concerns: concerns,
                                      onShowInDiff: onShowInDiff, onShowFinding: onShowFinding)
            }
        }
    }

    @ViewBuilder
    private func status(_ review: ReviewedPR, standing: Standing) -> some View {
        if ReviewApproval.approvedFromVerdi(review) {
            Label("Approved on GitHub", systemImage: "checkmark.seal.fill")
                .foregroundStyle(Color.appSuccess)
                .accessibilityIdentifier("approve-review-done")
        } else if let githubApproval {
            let note = Self.approvalNote(githubApproval, reviewedCommit: review.commitSha)
            Label(note.title, systemImage: "checkmark.seal.fill")
                .foregroundStyle(Color.appSuccess)
                .help(note.help)
                .accessibilityIdentifier("approve-review-done-on-github")
        } else if let settled = Self.settledNote(review.fate) {
            Text(settled)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("approve-review-settled")
        } else {
            nothingToPost(standing)
        }
    }

    @ViewBuilder
    private func actions(_ review: ReviewedPR, hasConcerns: Bool) -> some View {
        if hasConcerns {
            Button("Show Concerns…", systemImage: "list.bullet.rectangle") { sheet = .concerns }
                .buttonStyle(.bordered)
                .help("List the threads and findings this notice counts, with the place of each")
                .accessibilityIdentifier("approve-review-show-concerns")
        }
        if !ReviewApproval.approvedFromVerdi(review) && !isOwnPR && Self.settledNote(review.fate) == nil
            && !Self.coversReview(githubApproval, reviewedCommit: review.commitSha) {
            if isPosting {
                ProgressView().controlSize(.small).accessibilityLabel("Approving")
            }
            Button("Approve PR…", systemImage: "checkmark.seal") { sheet = .confirmation }
                .buttonStyle(.bordered)
                .disabled(isPosting || !didResolvePoster)
                .help("Approve the reviewed commit on GitHub without inline comments")
                .accessibilityIdentifier("approve-review")
        }
    }

    @ViewBuilder
    private func nothingToPost(_ standing: Standing) -> some View {
        if isOwnPR {
            Text("Nothing to post. You opened this PR, so you cannot approve it.")
                .foregroundStyle(.secondary)
        } else if standing.blocksApproval {
            Label("Not ready to approve: " + standing.reasons.joined(separator: " · "),
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.appWarning)
                .help(Self.standingHelp)
                .accessibilityIdentifier("approve-review-not-ready")
        } else {
            Text(standing.threadsFixed > 0 ? "Nothing to post. " + standing.fixedNote : "Nothing to post.")
                .foregroundStyle(.secondary)
                .help(standing.threadsFixed > 0 ? Self.standingHelp : "")
        }
    }

    /// Offers the check for threads no agent judged, and shows it while it runs
    @ViewBuilder
    private func threadCheckRow(_ review: ReviewedPR, unchecked: Int) -> some View {
        let check = ThreadVerdictCheck.shared
        if check.isRunning(review.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking \(unchecked) unresolved thread\(unchecked == 1 ? "" : "s") against the reviewed commit…")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Stop") { check.stop(review) }
                    .accessibilityIdentifier("approve-review-stop-thread-check")
            }
            .font(AppTypography.font(.callout))
        } else if unchecked > 0 {
            HStack {
                Spacer()
                Button("Check Threads", systemImage: "text.bubble") { check.start(review, store: store) }
                    .buttonStyle(.bordered)
                    .help("One agent reads the reviewed commit and says whether each unchecked thread is fixed. "
                          + "It uses the revalidation model and effort.")
                    .accessibilityIdentifier("approve-review-check-threads")
            }
        }
        if let failure = check.failures[review.id] {
            AppMessageBanner(message: failure)
        }
    }

    /// What still stands against approving the reviewed commit
    struct Standing: Equatable {
        var repeatedFindings = 0
        var postedFindings = 0
        /// Unresolved threads an agent says still apply
        var threadsOpen = 0
        /// Unresolved threads no agent gave a verdict for
        var threadsUnchecked = 0
        /// Unresolved threads an agent says the code now fixes, or no longer concerns
        var threadsFixed = 0
        /// The review saved no GitHub discussion, so its threads are not known
        var threadsUnknown = false

        var blocksApproval: Bool {
            threadsUnknown || repeatedFindings + postedFindings + threadsOpen + threadsUnchecked > 0
        }

        var reasons: [String] {
            var reasons: [String] = []
            if repeatedFindings > 0 {
                reasons.append(repeatedFindings == 1 ? "1 finding repeats an existing comment"
                               : "\(repeatedFindings) findings repeat existing comments")
            }
            if postedFindings > 0 {
                reasons.append("\(postedFindings) posted finding\(postedFindings == 1 ? "" : "s") still open")
            }
            if threadsOpen > 0 {
                reasons.append(threadsOpen == 1 ? "1 unresolved thread still applies"
                               : "\(threadsOpen) unresolved threads still apply")
            }
            if threadsUnchecked > 0 {
                reasons.append("\(threadsUnchecked) unresolved thread\(threadsUnchecked == 1 ? "" : "s") not checked")
            }
            if threadsUnknown {
                reasons.append("unresolved threads unknown: the review has no saved GitHub discussion")
            }
            return reasons
        }

        var fixedNote: String {
            threadsFixed == 1 ? "1 unresolved thread looks fixed; resolve it on GitHub."
                : "\(threadsFixed) unresolved threads look fixed; resolve them on GitHub."
        }
    }

    /// A merged or closed PR takes no approval, so the bar says that and offers neither Approve
    /// nor the thread check. Nil while the PR is open or its state was never read.
    nonisolated static func settledNote(_ fate: PRFate?) -> String? {
        switch fate?.state {
        case .merged: "This PR is merged, so there is nothing to approve."
        case .closed: "This PR is closed, so there is nothing to approve."
        case .open, nil: nil
        }
    }

    static let standingHelp = "Threads are as GitHub showed them when the review started. "
        + "The review does not repeat a concern already on the PR, so it checks each unresolved thread against the code instead."

    /// Unresolved inline threads come from the review's saved snapshot, with the agents' verdict
    /// for each; a thread with no verdict, as on reviews saved before verdicts were asked, counts
    /// as not checked rather than fixed
    nonisolated static func standing(of review: ReviewedPR, repeatedFindings: Int, postedFindings: Int) -> Standing {
        var standing = Standing(repeatedFindings: repeatedFindings, postedFindings: postedFindings,
                                threadsUnknown: review.conversation == nil)
        let statuses = Dictionary((review.threadStatuses ?? []).map { ($0.id, $0.status) },
                                  uniquingKeysWith: { first, _ in first })
        for thread in review.conversation?.unresolvedInlineThreads ?? [] {
            switch statuses[thread.id] {
            case .open: standing.threadsOpen += 1
            case .addressed, .obsolete: standing.threadsFixed += 1
            case nil: standing.threadsUnchecked += 1
            }
        }
        return standing
    }

    /// Only when the account is known: the lookup asks about that one login. A failed lookup
    /// changes nothing, so the bar and the saved approval stay as they were. A found answer is
    /// saved, so the list's icon follows an approval given or withdrawn on GitHub.
    private func lookUpGitHubApproval(_ review: ReviewedPR) async {
        guard !ReviewApproval.approvedFromVerdi(review), let posterLogin,
              let lookup = (transport ?? .live(prNumber: review.prNumber, repoPath: review.repoPath)).standingApproval
        else { return }
        let found: ReviewApproval.GitHubApproval?
        do { found = try await lookup(posterLogin) } catch { return }
        githubApproval = found
        store.updateGitHubApproval(reviewId: review.id,
                                   approved: Self.coversReview(found, reviewedCommit: review.commitSha))
    }

    /// An approval on the reviewed commit, or on an unknown one, needs no second approval; one on
    /// another commit leaves Approve offered, because GitHub may have new code since
    static func coversReview(_ approval: ReviewApproval.GitHubApproval?, reviewedCommit: String?) -> Bool {
        guard let approval else { return false }
        guard let approved = approval.commitSha, let reviewedCommit, !reviewedCommit.isEmpty else { return true }
        return approved == reviewedCommit
    }

    static func approvalNote(_ approval: ReviewApproval.GitHubApproval,
                             reviewedCommit: String?) -> (title: String, help: String) {
        guard !coversReview(approval, reviewedCommit: reviewedCommit), let approved = approval.commitSha,
              let reviewedCommit else {
            return ("Approved on GitHub", "You approved this PR on GitHub.")
        }
        return ("Approved on GitHub at \(approved.prefix(7))",
                "You approved commit \(approved.prefix(7)) on GitHub; this review read \(reviewedCommit.prefix(7)). "
                    + "Approve again to cover the reviewed commit.")
    }

    private func approve(_ review: ReviewedPR, comment: String?) async {
        isPosting = true
        errorMessage = nil
        defer { isPosting = false }
        do {
            try await ReviewApproval.approve(
                reviewedCommit: review.commitSha, comment: comment,
                transport: transport ?? .live(prNumber: review.prNumber, repoPath: review.repoPath)
            )
            store.markRecommendationsPosted(reviewId: review.id, recommendationIds: [],
                                            verdict: GitHubService.ReviewVerdict.approve.rawValue)
        } catch {
            Logger.error("PostComment", "Approval failed on #\(review.prNumber) in \(review.repoPath)",
                         context: ["detail": error.localizedDescription])
            errorMessage = "The approval was not posted: \(error.localizedDescription)"
        }
    }
}

/// Confirms an approval and lets the reviewer add an optional comment
private struct ApproveReviewSheet: View {
    let review: ReviewedPR
    let standing: ApproveReviewBar.Standing
    let onApprove: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var comment = ""

    var body: some View {
        VStack(spacing: 0) {
            AppSheetHeader(title: "Approve PR #\(review.prNumber)?", subtitle: review.prTitle) { EmptyView() }
            Divider()
            AppSheetBody {
                VStack(alignment: .leading, spacing: AppSpacing.section) {
                    if standing.blocksApproval {
                        AppMessageBanner(message: "This review leaves concerns open: "
                                         + standing.reasons.joined(separator: "; ") + ".")
                            .accessibilityIdentifier("approve-review-open-concerns")
                    }
                    Text(review.commitSha.map { "GitHub records the approval on commit \(String($0.prefix(7))), the one Verdi reviewed. No inline comments are posted." }
                         ?? "GitHub records the approval on the PR's current head. No inline comments are posted.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Comment (optional)")
                        .font(AppTypography.font(.caption).weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $comment)
                        .font(AppTypography.font(.body))
                        .frame(minHeight: 80)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color.appEditorBackground, in: .rect(cornerRadius: AppCornerRadius.control))
                        .accessibilityIdentifier("approve-review-comment")
                }
            }
            Divider()
            AppSheetFooter {
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Approve") {
                        dismiss()
                        onApprove(comment.isEmpty ? nil : comment)
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("approve-review-confirm")
                }
            }
        }
        .frame(minWidth: 460, idealWidth: 520, minHeight: 300)
    }
}
