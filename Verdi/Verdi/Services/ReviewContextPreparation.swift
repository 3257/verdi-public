import Foundation

struct ReviewPreparationSettings: Sendable {
    var useWorktrees: Bool
    var inlineChangedFiles: Bool
    var searchRoots: [String]
    static func current() -> Self {
        Self(useWorktrees: ReviewWorktreeSettings.useWorktrees,
             inlineChangedFiles: ReviewContextSettings.inlineChangedFiles,
             searchRoots: LocalCloneSettings.searchRoots)
    }
}

struct ReviewPreparationDependencies: Sendable {
    var fetchDiff: @Sendable (String, String) async throws -> String
    var fetchDelta: @Sendable (String, String, String) async -> String?
    /// Merge base of base branch and head on GitHub, for reviews prepared without a checkout
    var fetchMergeBase: @Sendable (String, String, String) async -> String? = { _, _, _ in nil }
    /// GitHub's comparison of two commits (repo, base, head), to scope a re-review delta without a checkout
    var fetchComparison: @Sendable (String, String, String) async -> DeltaDiff.GitHubComparison? = { _, _, _ in nil }
    /// Leases a worktree slot: clone path, "owner/repo", PR head, and the slot to prefer when free
    var acquireWorktree: @Sendable (String, String, PRCheckoutTarget, URL?) async throws -> ReviewWorktreeLease? = {
        try await ReviewWorktreePool.shared.acquire(
            clonePath: $0, repoPath: $1, target: $2,
            fresh: ReviewWorktreeSettings.consumeRecreateFlag(), preferredPath: $3
        )
    }
    static let live = Self(
        fetchDiff: { try await DiffFetcher.fetchDiff(prNumber: $0, repoPath: $1) },
        fetchDelta: { await DeltaDiff.fromGitHub(repoPath: $0, previousSha: $1, headSha: $2) },
        fetchMergeBase: { await DeltaDiff.mergeBaseFromGitHub(repoPath: $0, baseBranch: $1, headSha: $2) },
        fetchComparison: { await DeltaDiff.comparisonFromGitHub(repoPath: $0, base: $1, head: $2) }
    )
}

/// Code preparation is separate from UI/session orchestration.
enum ReviewContextPreparation {
    /// One entry per CI check for pr.json. `isRequired` is present only when GitHub said whether the
    /// base branch requires it. A check run reports `status` and, once complete, a
    /// `conclusion`; a commit status reports only `state`, so `result` takes whichever exists.
    static func stagedChecks(_ checks: [PRReadinessChecker.ViewPayload.Check]) -> [[String: String]] {
        checks.map { check in
            var entry = ["name": check.displayName]
            entry["workflow"] = check.workflowName
            entry["status"] = check.status
            entry["result"] = check.conclusion ?? check.state ?? check.status
            entry["url"] = check.displayURL
            entry["isRequired"] = check.isRequired.map { $0 ? "true" : "false" }
            return entry
        }
    }

    /// Instruction files the PR adds, edits or deletes, or nil when that cannot be told. A
    /// re-review's changed files are only the new commits, so a checkout is also compared with
    /// the merge base; without a checkout, only the changed files are staged at all.
    static func changedInstructionFiles(in context: ReviewCodeContext?) async -> [String]? {
        guard let context else { return [] }
        var paths = Set(context.changedFiles)
        var imported: Set<String> = []
        if let checkout = context.checkoutPath {
            if let base = context.mergeBaseSha,
               let names = try? await ReviewWorktreePool.gitAsync(["diff", "--name-only", base, "HEAD"],
                                                                  in: checkout) {
                paths.formUnion(names.split(separator: "\n").map(String.init))
                imported = await importedInstructionFiles(atMergeBase: base, in: checkout)
            } else if context.incremental != nil {
                return nil
            }
        }
        return instructionFiles(among: paths, imported: imported)
    }

    /// The same for a checkout that has no staged file list, such as a terminal session's. Nil
    /// without a merge base, and when git cannot compare the checkout with it.
    static func changedInstructionFiles(inCheckout checkout: URL, mergeBase: String?) async -> [String]? {
        guard let base = mergeBase, !base.isEmpty,
              let names = try? await ReviewWorktreePool.gitAsync(["diff", "--name-only", base, "HEAD"],
                                                                 in: checkout) else { return nil }
        return instructionFiles(among: Set(names.split(separator: "\n").map(String.init)),
                                imported: await importedInstructionFiles(atMergeBase: base, in: checkout))
    }

    private static func instructionFiles(among paths: Set<String>, imported: Set<String>) -> [String] {
        // Compared without case, as the default macOS file system opens them
        let importedNames = Set(imported.map { $0.lowercased() })
        return paths.compactMap { path in
            if RepositoryInstructionFiles.contains(path) { return path }
            return importedNames.contains(path.lowercased()) ? path + " (imported by an instruction file)" : nil
        }.sorted()
    }

    /// Files the merge base's instruction files import with `@path`. The checkout's instruction
    /// files are the trusted ones only while the PR leaves these alone too.
    static func importedInstructionFiles(atMergeBase base: String, in checkout: URL) async -> Set<String> {
        guard let listing = try? await ReviewWorktreePool.gitAsync(["ls-tree", "-r", "-z", "--name-only", base],
                                                                   in: checkout) else { return [] }
        let roots = listing.split(separator: "\0").map(String.init).filter(RepositoryInstructionFiles.contains)
        return await RepositoryInstructionFiles.importedFiles(from: roots) { path in
            try? await ReviewWorktreePool.gitAsync(["show", "\(base):\(path)"], in: checkout)
        }
    }

    /// The agent context for a run in `context`. The checkout holds the PR's own instruction
    /// files, so they are left out when the PR changes them; a provider that loads them by
    /// itself gets a warning instead of a claim. Guidance files are read at the merge base for
    /// the same reason (`ReviewGuidanceLoader`). Returns a log line when the run deviates, and
    /// `loadsChangedInstructions` when the provider read instruction files the PR may have written.
    static func guardingInstructions(
        _ configuration: ReviewAgentContextConfiguration, context: ReviewCodeContext?, provider: any PRReviewProvider
    ) async -> (configuration: ReviewAgentContextConfiguration, note: String?, loadsChangedInstructions: Bool) {
        let loadsItself = provider.loadsRepositoryInstructionsItself
        guard configuration.scope.loadsRepositoryInstructions || loadsItself else { return (configuration, nil, false) }
        let changed = await changedInstructionFiles(in: context)
        if changed?.isEmpty == true { return (configuration, nil, false) }
        let what = changed.map { files in
            "this PR changes " + files.prefix(5).joined(separator: ", ")
                + (files.count > 5 ? " and \(files.count - 5) more" : "")
        } ?? "Verdi could not tell whether this PR changes them"
        if loadsItself {
            return (configuration, "Warning: \(provider.name) loads instruction files from the checkout itself, "
                + "and \(what). Read its findings with that in mind.", true)
        }
        var guarded = configuration
        guarded.skipsRepositoryInstructions = true
        return (guarded, "Repository instructions skipped: \(what).", false)
    }

    /// Prepare a worktree (when the repository has a local clone) and pre-fetch the diff.
    /// Returns the context for the prompt, the lease to release afterwards, and a temp folder
    /// to delete afterwards (used when the diff is staged without a worktree).
    /// `preferredPath` names the slot a saved provider session ran in, so a resume can reuse it.
    static func prepare(
        prNumber: String,
        repoPath: String,
        prURL: URL,
        prTitle: String,
        head: HeadlessPRReview.PRHead?,
        localClone: ResolvedClone?,
        incremental seed: IncrementalSeed? = nil,
        pinnedMergeBase: String? = nil,
        preferredPath: URL? = nil,
        settings: ReviewPreparationSettings = .current(),
        dependencies: ReviewPreparationDependencies = .live,
        onEvent: @Sendable @escaping (ReviewProgressEvent) -> Void
    ) async -> (context: ReviewCodeContext?, lease: ReviewWorktreeLease?, tempDirectory: URL?) {
        guard !Task.isCancelled else { return (nil, nil, nil) }
        var context = ReviewCodeContext()

        /// Replace the full diff with the delta since the reviewed commit
        func applyDelta(_ diff: String, commitCount: Int?, headSha: String, seed: IncrementalSeed) {
            let files = DeltaDiff.changedFiles(in: diff)
            context.diff = diff
            context.changedFiles = files
            context.incremental = IncrementalReviewContext(
                previousSha: seed.previousSha, headSha: headSha, deltaDiff: diff, deltaFiles: files,
                commitCount: commitCount, priorFindings: seed.priorFindings, postedIds: seed.postedIds,
                previousSummary: seed.previousSummary
            )
            let commits = commitCount.map { "\($0) new commit\($0 == 1 ? "" : "s")" } ?? "new commits"
            onEvent(.log("Incremental review: \(commits) since \(seed.previousSha.prefix(7)), \(files.count) file\(files.count == 1 ? "" : "s"), \(seed.priorFindings.count) previous finding\(seed.priorFindings.count == 1 ? "" : "s")"))
        }
        context.headSha = head?.headRefOid
        context.headBranch = head?.headRefName
        context.baseBranch = head?.baseRefName

        // Diff first: useful with or without a checkout
        let fetchedDiff: String?
        if let pinnedMergeBase, let sha = head?.headRefOid {
            var localDiff: String?
            if let localClone {
                localDiff = try? await ReviewWorktreePool.gitAsync(["diff", "\(pinnedMergeBase)...\(sha)"],
                                                                   in: localClone.path)
            }
            if let localDiff {
                fetchedDiff = localDiff
            } else {
                fetchedDiff = await dependencies.fetchDelta(repoPath, pinnedMergeBase, sha)
            }
            // Do not substitute a live PR diff if the immutable comparison is unavailable.
            guard fetchedDiff != nil else { return (nil, nil, nil) }
            context.mergeBaseSha = pinnedMergeBase
        } else {
            fetchedDiff = try? await dependencies.fetchDiff(prNumber, repoPath)
        }
        if let diff = fetchedDiff {
            context.diff = diff
            context.changedFiles = DeltaDiff.changedFiles(in: diff)
            onEvent(.log("Pre-fetched diff: \(context.changedFiles.count) files, \(diff.count / 1000) KB"))
        }

        // Metadata written next to the diff so agents read instead of fetch
        func metadataJSON(mergeBase: String?) throws -> Data {
            var metadata: [String: Any] = [
                "number": prNumber, "title": prTitle, "url": prURL.absoluteString, "repo": repoPath,
                "headSha": head?.headRefOid ?? "", "headBranch": head?.headRefName ?? "", "baseBranch": head?.baseRefName ?? "",
                "mergeBase": mergeBase ?? "", "additions": head?.additions ?? 0, "deletions": head?.deletions ?? 0
            ]
            if let checks = head?.statusCheckRollup {
                metadata["checks"] = stagedChecks(checks)
            }
            return try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
        }

        /// API-only fallback: stage the files in a per-review temp folder so the prompt
        /// always points at a real location, even when the diff is too big to inline.
        /// Log what was pasted into the prompt versus left for the agents
        func logInlining(_ inlined: [ReviewFileSnapshot], omitted: [String]) {
            let kb = inlined.reduce(0) { $0 + $1.contents.count } / 1000
            var line = "Inlined \(inlined.count) changed file\(inlined.count == 1 ? "" : "s") (\(kb) KB) into every agent prompt"
            if !omitted.isEmpty { line += "; \(omitted.count) left for agents to read on demand" }
            onEvent(.log(line))
        }

        func stageInTempFolder() async -> (context: ReviewCodeContext?, lease: ReviewWorktreeLease?, tempDirectory: URL?) {
            guard !Task.isCancelled else { return (nil, nil, nil) }
            // Investigate needs the reviewed comparison, which the worktree path reads from git.
            // A re-review needs it to leave out base-branch commits merged in after the review.
            if context.mergeBaseSha == nil, let head {
                context.mergeBaseSha = await dependencies.fetchMergeBase(
                    repoPath, head.baseRefName, head.headRefOid
                )
            }
            if let seed, let headSha = head?.headRefOid {
                let mergeBase = context.mergeBaseSha ?? ""
                async let deltaFetch = dependencies.fetchDelta(repoPath, seed.previousSha, headSha)
                async let sinceReviewFetch = dependencies.fetchComparison(repoPath, seed.previousSha, headSha)
                async let baseSinceReviewFetch = dependencies.fetchComparison(repoPath, mergeBase, seed.previousSha)
                let (delta, sinceReview, baseSinceReview) = await (deltaFetch, sinceReviewFetch, baseSinceReviewFetch)
                if let delta {
                    if let scoped = DeltaDiff.scopeGitHubDelta(
                        delta, previousSha: seed.previousSha, prDiff: context.diff,
                        sinceReview: sinceReview, baseSinceReview: baseSinceReview
                    ) {
                        applyDelta(scoped.diff, commitCount: scoped.commitCount, headSha: headSha, seed: seed)
                    } else if sinceReview == nil {
                        onEvent(.log("Could not confirm reviewed commit \(seed.previousSha.prefix(7)) is an ancestor "
                                     + "of the head; running a full review"))
                    } else {
                        onEvent(.log("Reviewed commit \(seed.previousSha.prefix(7)) is not an ancestor of the head "
                                     + "(rebased?); running a full review"))
                    }
                } else {
                    onEvent(.log("Could not compare \(seed.previousSha.prefix(7))...\(headSha.prefix(7)) on GitHub; running a full review"))
                }
            }
            guard let diff = context.diff else { return (nil, nil, nil) }
            let safeRepo = repoPath.replacing("/", with: "__")
            let dir = FileManager.default.temporaryDirectory
                .appending(path: HeadlessPRReview.stagingFolderName)
                .appending(path: "\(safeRepo)-\(prNumber)-\(UUID().uuidString)")
            do {
                try ReviewWorktreePool.writeContextFiles(
                    to: dir, metadataJSON: try metadataJSON(mergeBase: context.mergeBaseSha),
                    diff: diff, changedFiles: context.changedFiles
                )
                context.contextDirectory = dir
                // Read the changed files once through the API so agents don't each fetch them
                if settings.inlineChangedFiles, let sha = head?.headRefOid, !context.changedFiles.isEmpty {
                    let loaded = await ChangedFileInliner.fetchFromGitHub(paths: context.changedFiles, repoPath: repoPath, sha: sha, into: dir)
                    context.inlinedFiles = loaded.inlined
                    context.omittedFiles = loaded.omitted
                    context.filesDirectory = loaded.inlined.isEmpty && loaded.omitted.count == context.changedFiles.count ? nil : dir.appending(path: "files")
                    logInlining(loaded.inlined, omitted: loaded.omitted)
                }
                return (context, nil, dir)
            } catch {
                onEvent(.log("Could not stage the diff on disk (\(error.localizedDescription)); inlining what fits"))
                return (context, nil, nil)
            }
        }

        guard !Task.isCancelled else { return (nil, nil, nil) }
        guard settings.useWorktrees else { return await stageInTempFolder() }
        guard let localClone else {
            let roots = settings.searchRoots.joined(separator: ", ")
            onEvent(.log("No local clone of \(repoPath) under \(roots); reviewing through the API"))
            onEvent(.withoutLocalClone)
            context.reviewedWithoutLocalClone = true
            return await stageInTempFolder()
        }
        guard let head else {
            onEvent(.log("Could not read the PR head; reviewing through the API"))
            return await stageInTempFolder()
        }
        let clonePath = localClone.path.path
        onEvent(.log("Local clone: \(clonePath) (\(localClone.sourceDescription))"))

        let target = PRCheckoutTarget(prNumber: prNumber, headSha: head.headRefOid, headBranch: head.headRefName, baseBranch: head.baseRefName)
        var acquiredLease: ReviewWorktreeLease?
        do {
            guard let lease = try await dependencies.acquireWorktree(clonePath, repoPath, target, preferredPath) else {
                onEvent(.log("All \(ReviewWorktreePool.maxSlotsPerRepository) worktree slots are busy; reviewing through the API"))
                return await stageInTempFolder()
            }
            acquiredLease = lease
            try Task.checkCancellation()
            onEvent(.log("Using \(lease.summary) at \(lease.path.path)"))

            context.checkoutPath = lease.path
            context.contextDirectory = lease.contextDirectory
            context.headSha = lease.headSha
            context.headBranch = lease.headBranch
            context.baseBranch = lease.baseBranch
            context.mergeBaseSha = pinnedMergeBase ?? lease.mergeBaseSha

            if let seed {
                if let delta = await DeltaDiff.fromWorktree(
                    lease.path, previousSha: seed.previousSha, mergeBaseSha: context.mergeBaseSha
                ) {
                    applyDelta(delta.diff, commitCount: delta.commitCount, headSha: lease.headSha, seed: seed)
                } else {
                    onEvent(.log("Reviewed commit \(seed.previousSha.prefix(7)) is not an ancestor of the head (rebased?); running a full review"))
                }
            }
            // After the delta swap, so a re-review's pr.diff holds the new commits the prompt describes
            try ReviewWorktreePool.shared.stageContext(
                in: lease, metadataJSON: try metadataJSON(mergeBase: context.mergeBaseSha),
                diff: context.diff ?? "", changedFiles: context.changedFiles
            )

            // Read the changed files from the worktree once, for every agent
            if settings.inlineChangedFiles, !context.changedFiles.isEmpty {
                let loaded = ChangedFileInliner.load(paths: context.changedFiles, from: lease.path)
                context.inlinedFiles = loaded.inlined
                context.omittedFiles = loaded.omitted
                logInlining(loaded.inlined, omitted: loaded.omitted)
            }
            return (context, lease, nil)
        } catch {
            if let acquiredLease { await ReviewWorktreePool.shared.release(acquiredLease, clonePath: clonePath) }
            guard !Task.isCancelled else { return (nil, nil, nil) }
            onEvent(.log("Worktree unavailable (\(error.localizedDescription)); reviewing through the API"))
            return await stageInTempFolder()
        }
    }

}
