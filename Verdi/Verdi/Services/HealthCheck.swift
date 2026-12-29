import Foundation

// MARK: - Model

enum HealthState: Equatable, Sendable {
    case ok
    case warning
    case error
    case info
}

/// One line of the health panel: what was checked, how it went, and why
struct HealthCheckResult: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let state: HealthState
    let detail: String
    /// What would fix it, when the answer is one click. The checks stay pure and name the fix;
    /// the Settings row is what knows how to perform it.
    var fix: HealthFix?
}

/// A fix a health row can offer directly
enum HealthFix: String, Equatable, Sendable {
    /// Ask for a folder and add it to the clone search roots
    case addCloneFolder
    /// Ask for the folder the review notes are mirrored into
    case chooseNotesFolder

    /// What the button says
    var label: String {
        switch self {
        case .addCloneFolder: "Add folder…"
        case .chooseNotesFolder: "Choose folder…"
        }
    }
}

/// Occupancy of a repository's worktree slots
struct WorktreeSlotSummary: Equatable, Sendable {
    var total: Int
    var existing = 0
    var leasedHere = 0
    var lockedElsewhere = 0
    var stale = 0
    var free = 0
}

// MARK: - Checker

/// Answers "why would a review fail right now?" before anything is spent. The pure functions build
/// results from inputs so they can be tested; `run` gathers the inputs.
enum HealthChecker {
    /// Each repository path's provider. A path configured twice keeps its first entry; settings
    /// once accepted duplicates, and those must not crash the check.
    static func providersByRepoPath<Provider>(
        _ repositories: [ConfiguredRepository],
        provider: (String) -> Provider
    ) -> [String: Provider] {
        Dictionary(repositories.map { ($0.repoPath, provider($0.repoPath)) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// Everything, in display order
    static func run(
        repositories: [ConfiguredRepository],
        provider: PRReviewProvider,
        providersByRepoPath: [String: PRReviewProvider] = [:]
    ) async -> [HealthCheckResult] {
#if FIXTURE_RUNTIME
        // Health checks probe gh, provider CLIs and account routing. Keep fixture UI runs fully
        // offline and independent of the operator's CLI sessions and Keychain state.
        if FixtureContext.shared?.isActive == true {
            let routes = repositories.map { repository in
                (repoPath: repository.repoPath, account: repository.githubAccount ?? "fixture-account",
                 pinned: repository.githubAccount != nil)
            }
            return [
                HealthCheckResult(
                    id: "fixture", title: "Fixture environment", state: .ok,
                    detail: "CLI, Keychain and network checks are disabled in UI fixtures"
                ),
                repositoryRoutingCheck(routes: routes)
            ]
        }
#endif
        var results: [HealthCheckResult] = []

        // GitHub CLI and its session
        let ghFound = ExecutableFinder.find("gh") != nil
        let account = ghFound ? await Task.detached(priority: .utility) { GitHubCLISessionProbe.loggedInAccount() }.value : nil
        results.append(ghCheck(found: ghFound, account: account, mode: GitHubAuthMode.current()))

        // Repositories that pin their own gh account, and whether gh still has it
        let pinned = repositories.compactMap { repo in
            repo.githubAccount.map { (repoPath: repo.repoPath, account: $0) }
        }
        if !pinned.isEmpty {
            let known = ghFound ? await GitHubCLIAccounts.available().map(\.login) : []
            results.append(repositoryAccountsCheck(
                assignments: pinned,
                knownAccounts: known
            ))
        }

        let tokenProfileAssignments = repositories.compactMap { repo in
            repo.githubTokenProfileID.map { (repoPath: repo.repoPath, profileID: $0) }
        }
        if !tokenProfileAssignments.isEmpty {
            let store = CredentialStoreProvider.shared
            let available = store.githubTokenProfiles(for: .default).filter {
                store.githubToken(for: $0.id, instance: .default) != nil
            }
            results.append(repositoryTokenProfilesCheck(
                assignments: tokenProfileAssignments,
                availableProfiles: available
            ))
        }

        // What each repository will actually be fetched as, whether selected directly or routed
        if ghFound, !repositories.isEmpty {
            let paths = repositories.map(\.repoPath)
            let pinnedPaths = Set(pinned.map(\.repoPath)).union(tokenProfileAssignments.map(\.repoPath))
            let store = CredentialStoreProvider.shared
            let profileNames = Dictionary(uniqueKeysWithValues: store.githubTokenProfiles(for: .default).map { ($0.id, $0.name) })
            let routes = await Task.detached(priority: .utility) {
                paths.map { path in
                    if let profileID = RepositoryOverrideIndex.githubTokenProfileID(forRepoPath: path) {
                        let name = profileNames[profileID] ?? "missing PAT profile"
                        let account: String? = "PAT profile \(name)"
                        return (repoPath: path, account: account, pinned: true)
                    }
                    return (repoPath: path, account: GitHubAccountRouter.account(forRepoPath: path), pinned: pinnedPaths.contains(path))
                }
            }.value
            results.append(repositoryRoutingCheck(routes: routes))
        }

        // Review provider
        if provider.transport == .cli {
            let executable = provider.cliExecutablePath
            var version: String?
            if let executable { version = await versionOutput(of: executable) }
            results.append(providerCheck(name: provider.name, executable: executable, versionOutput: version))
            switch provider.cliExecutableName {
            case "claude":
                let authentication = await ClaudeConfigSettings.authStatus()
                results.append(HealthCheckResult(id: "claudeConfig", title: "Claude configuration",
                    state: authentication.loggedIn == true ? .ok : .warning, detail: authentication.description))
            case "codex":
                let authentication = await CodexConfigSettings.authStatus()
                results.append(HealthCheckResult(id: "codexConfig", title: "Codex configuration",
                    state: authentication.loggedIn == true ? .ok : .warning, detail: authentication.description))
            default:
                break
            }
        }

        // Repository overrides are independent review configurations, not a cosmetic label.
        // Check them here before a queued review discovers a missing CLI or account.
        for repository in repositories where repository.isEnabled && repository.reviewProvider != nil {
            guard let repositoryProvider = providersByRepoPath[repository.repoPath] else { continue }
            if repositoryProvider.transport == .cli {
                let executable = repositoryProvider.cliExecutablePath
                results.append(providerCheck(
                    id: "provider-\(repository.id)",
                    title: "\(repository.displayName) review provider",
                    name: repositoryProvider.name,
                    executable: executable,
                    versionOutput: nil
                ))
            }
            switch repositoryProvider.cliExecutableName {
            case "claude":
                let authentication = await ClaudeConfigSettings.authStatus(forRepoPath: repository.repoPath)
                results.append(HealthCheckResult(id: "claudeConfig-\(repository.id)",
                    title: "\(repository.displayName) Claude configuration",
                    state: authentication.loggedIn == true ? .ok : .warning, detail: authentication.description))
            case "codex":
                let authentication = await CodexConfigSettings.authStatus(forRepoPath: repository.repoPath)
                results.append(HealthCheckResult(id: "codexConfig-\(repository.id)", title: "\(repository.displayName) Codex configuration",
                    state: authentication.loggedIn == true ? .ok : .warning, detail: authentication.description))
            default:
                break
            }
        }

        // Identity for "needs me"
        results.append(identityCheck(GitHubIdentityStore.current()))

        // Clone search folders
        let roots = LocalCloneSettings.searchRoots
        let existingRoots = roots.filter { FileManager.default.fileExists(atPath: ($0 as NSString).expandingTildeInPath) }
        results.append(searchRootsCheck(roots: roots, existing: existingRoots))

        // Each enabled repository: clone, then slots
        for repo in repositories where repo.isEnabled {
            let resolved = LocalCloneLocator.resolve(for: repo)
            var problem: String?
            if resolved == nil, let path = repo.localPath, !path.isEmpty {
                problem = LocalCloneLocator.validate(clonePath: path, repoPath: repo.repoPath).problem
            }
            results.append(cloneCheck(repo: repo, resolved: resolved, configuredProblem: problem))
            if let moved = await RepositoryNameResolver.shared.movedPath(for: repo.repoPath) {
                results.append(movedCheck(repo: repo, canonical: moved))
            }
            if let resolved {
                let summary = await ReviewWorktreePool.shared.slotSummary(clonePath: resolved.path.path, repoPath: repo.repoPath)
                results.append(slotsCheck(repo: repo, summary: summary))
            }
        }

        // Where the collected notes are mirrored
        results.append(notesSyncCheck(await notesSyncStatus(repositories: repositories)))

        // Current review configuration, for the record
        results.append(configurationCheck(providerType: provider.type))
        return results
    }

    // MARK: Notes sync

    /// Everything the notes check needs, gathered so the check itself stays pure
    struct NotesSyncStatus: Equatable, Sendable {
        var enabled: Bool
        var summary: String
        var targetPaths: [String] = []
        var problems: [String] = []
        var noteCount: Int = 0
        var mirroredRecordCount: Int = 0
        var mirroredRepositoryCount: Int = 0
        var lastMirrorWriteAt: Date?
        var encryptedFileCount = 0
        var folderExists: Bool = false
        var insideGitRepository: Bool = false
        /// Whether the chosen commit policy needs the target to be a git repository
        var requiresGit: Bool = false
        /// Where the notes go, which decides whether choosing a folder would help
        var mode: ReviewNotesSyncMode = .dedicated
    }

    static func notesSyncStatus(repositories: [ConfiguredRepository]) async -> NotesSyncStatus {
        var status = await MainActor.run { () -> NotesSyncStatus in
            let store = ReviewNotesStore.shared
            let resolved = ReviewNotesSync.targets(notes: store.all, repositories: repositories)
            var encryptionProblems: [String] = []
            if ReviewNotesSyncSettings.encryptExports {
                if let problem = ExportEncryptionSession.shared.problem { encryptionProblems.append(problem) }
                else if (try? ExportEncryptionSession.shared.resolvedPassword()) == nil {
                    encryptionProblems.append(EncryptedGitArchive.Failure.missingPassword.localizedDescription)
                }
            }
            let mirrorPaths: [URL]
            switch ReviewNotesSyncSettings.mode {
            case .dedicated:
                let path = ReviewNotesSyncSettings.dedicatedPath.trimmingCharacters(in: .whitespaces)
                mirrorPaths = path.isEmpty ? [] : [URL(fileURLWithPath: (path as NSString).expandingTildeInPath)]
            case .inRepository:
                mirrorPaths = repositories.compactMap { repository in
                    repository.resolvedClone?.path.appending(path: ReviewNotesSyncSettings.repositoryFolder)
                }
            }
            return NotesSyncStatus(
                enabled: ReviewNotesSyncSettings.enabled,
                summary: ReviewNotesSyncSettings.summary,
                targetPaths: mirrorPaths.map(\.path),
                problems: resolved.problems + encryptionProblems,
                noteCount: store.live.count,
                requiresGit: ReviewNotesSyncSettings.commitPolicy != .never,
                mode: ReviewNotesSyncSettings.mode
            )
        }
        let mirrorPaths = status.targetPaths
        let inventory = await Task.detached(priority: .utility) {
            scanMirrorInventory(paths: mirrorPaths)
        }.value
        status.mirroredRecordCount = inventory.records
        status.mirroredRepositoryCount = inventory.repositories
        status.lastMirrorWriteAt = inventory.lastWrittenAt
        status.encryptedFileCount = inventory.encryptedFiles
        guard status.enabled, let first = status.targetPaths.first else { return status }

        let directory = URL(fileURLWithPath: first)
        status.folderExists = FileManager.default.fileExists(atPath: directory.path)
        // A folder that does not exist yet is created on the next write, so ask its nearest parent
        let probe = status.folderExists ? directory : directory.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: probe.path) {
            let answer = try? await ReviewWorktreePool.gitAsync(["rev-parse", "--is-inside-work-tree"], in: probe)
            status.insideGitRepository = answer?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        } else {
            status.insideGitRepository = false
        }
        return status
    }

    /// Whether the notes have somewhere to go, and whether that place can hold them
    static func notesSyncCheck(_ status: NotesSyncStatus) -> HealthCheckResult {
        let title = "Notes & Findings"
        guard status.enabled else {
            let detail = status.noteCount == 0
                ? "No notes yet; mirroring is off, so they would live only in this app"
                : "\(status.noteCount) note\(status.noteCount == 1 ? "" : "s"), mirroring off, so they live only in this app"
            return HealthCheckResult(id: "notesSync", title: title, state: .info, detail: "\(detail) · \(mirrorInventoryDescription(status))")
        }
        if let problem = status.problems.first {
            return HealthCheckResult(id: "notesSync", title: title, state: .error, detail: problem,
                                     fix: status.mode == .dedicated ? .chooseNotesFolder : nil)
        }
        guard let first = status.targetPaths.first else {
            return HealthCheckResult(id: "notesSync", title: title, state: .warning, detail: "\(status.summary): nothing to mirror yet")
        }
        let where_ = status.targetPaths.count > 1 ? "\(first) and \(status.targetPaths.count - 1) more" : first
        if status.requiresGit && !status.insideGitRepository {
            return HealthCheckResult(id: "notesSync", title: title, state: .error,
                                     detail: "\(where_) is not inside a git repository, so the chosen commit step cannot run",
                                     fix: status.mode == .dedicated ? .chooseNotesFolder : nil)
        }
        if !status.insideGitRepository {
            return HealthCheckResult(id: "notesSync", title: title, state: .warning,
                                     detail: "\(where_) is not inside a git repository, so the notes are copied but not versioned",
                                     fix: status.mode == .dedicated ? .chooseNotesFolder : nil)
        }
        let created = status.folderExists ? "" : ", created on the next write"
        return HealthCheckResult(id: "notesSync", title: title, state: .ok,
                                 detail: "\(status.noteCount) note\(status.noteCount == 1 ? "" : "s") → \(where_)\(created) · \(status.summary) · \(mirrorInventoryDescription(status))")
    }

    private static func mirrorInventoryDescription(_ status: NotesSyncStatus) -> String {
        let date = status.lastMirrorWriteAt.map { ISO8601DateFormatter().string(from: $0) } ?? "never written"
        if status.encryptedFileCount > 0 { return "\(status.encryptedFileCount) encrypted export files · last written \(date)" }
        return "\(status.mirroredRecordCount) mirrored records across \(status.mirroredRepositoryCount) repositories · last written \(date)"
    }

    private static func scanMirrorInventory(paths: [String]) -> (records: Int, repositories: Int, lastWrittenAt: Date?, encryptedFiles: Int) {
        var records = 0
        var encryptedFiles = 0
        var repositories = Set<String>()
        var lastWrittenAt: Date?
        let manager = FileManager.default
        for path in paths {
            let root = URL(fileURLWithPath: path)
            guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in enumerator {
                if file.lastPathComponent == ".git" {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]), values.isRegularFile == true else { continue }
                if let modified = values.contentModificationDate, modified > (lastWrittenAt ?? .distantPast) { lastWrittenAt = modified }
                let name = file.lastPathComponent
                if file.pathExtension == "enc" { encryptedFiles += 1; continue }
                if name.hasSuffix(".feedback.json") || name.hasSuffix(".reviews.json") {
                    guard let data = try? Data(contentsOf: file),
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let entries = object["records"] as? [[String: Any]] else { continue }
                    records += entries.count
                    if let repo = object["repoPath"] as? String, !repo.isEmpty, repo != "unattributed" { repositories.insert(repo.lowercased()) }
                    for entry in entries {
                        if let record = entry["record"] as? [String: Any], let repo = record["repoPath"] as? String { repositories.insert(repo.lowercased()) }
                    }
                } else if file.pathExtension == "json",
                          (name == "global.json" || name.contains("__")),
                          !name.hasSuffix(".feedback.json"), !name.hasSuffix(".reviews.json"),
                          let data = try? Data(contentsOf: file),
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let notes = object["payload"] as? [[String: Any]] {
                    records += notes.count
                    for note in notes { if let repo = note["repoPath"] as? String { repositories.insert(repo.lowercased()) } }
                } else if file.pathExtension == "md", file.path.contains("/documents/") {
                    records += 1
                    let components = file.pathComponents
                    if let index = components.lastIndex(of: "documents"), components.indices.contains(index + 1) {
                        repositories.insert(components[index + 1].lowercased())
                    }
                }
            }
        }
        return (records, repositories.count, lastWrittenAt, encryptedFiles)
    }

    // MARK: Pure checks

    static func ghCheck(found: Bool, account: String?, mode: GitHubAuthMode) -> HealthCheckResult {
        guard found else {
            return HealthCheckResult(id: "gh", title: "GitHub CLI", state: .error, detail: "gh not found. Install with: brew install gh")
        }
        switch mode {
        case .restAPI:
            return HealthCheckResult(id: "gh", title: "GitHub CLI", state: .info, detail: "Found; connection mode is REST API with token, so the gh session is not used for listing")
        case .ghCLI, .ghCLIWithToken:
            if let account {
                return HealthCheckResult(id: "gh", title: "GitHub CLI", state: .ok, detail: "Logged in as \(account)" + (mode == .ghCLIWithToken ? ", token injected for gh" : ""))
            }
            return HealthCheckResult(id: "gh", title: "GitHub CLI", state: .error, detail: "Found but not logged in. Run: gh auth login")
        }
    }

    /// Which Claude configuration, and so which account, the reviews run under
    static func claudeConfigCheck(
        id: String = "claudeConfig",
        title: String = "Claude configuration",
        summary: String,
        directoryExists: Bool,
        account: ClaudeConfigSettings.Account?
    ) -> HealthCheckResult {
        guard directoryExists else {
            return HealthCheckResult(id: id, title: title, state: .error, detail: "\(summary): folder does not exist; reviews would start logged out")
        }
        guard account != nil else {
            return HealthCheckResult(id: id, title: title, state: .warning, detail: "\(summary): no signed-in account found; run claude once with this configuration")
        }
        return HealthCheckResult(id: id, title: title, state: .ok, detail: summary)
    }

    static func codexConfigCheck(id: String = "codexConfig", title: String = "Codex configuration", homePath: String, directoryExists: Bool) -> HealthCheckResult {
        let trimmed = homePath.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return HealthCheckResult(id: id, title: title, state: .info, detail: "Codex CLI default (~/.codex)")
        }
        guard directoryExists else {
            return HealthCheckResult(id: id, title: title, state: .error, detail: "\(trimmed): folder does not exist")
        }
        return HealthCheckResult(id: id, title: title, state: .ok, detail: trimmed)
    }

    /// Repositories that name their own gh account; a missing account otherwise silently falls
    /// back to whichever account is active.
    static func repositoryAccountsCheck(
        assignments: [(repoPath: String, account: String)],
        knownAccounts: [String]
    ) -> HealthCheckResult {
        let title = "Repository GitHub accounts"
        let missing = assignments.filter { !knownAccounts.contains($0.account) }

        if !missing.isEmpty {
            let detail = missing
                .map { "\($0.repoPath) names \($0.account)" }
                .joined(separator: ", ")
            return HealthCheckResult(
                id: "repositoryAccounts",
                title: title,
                state: .error,
                detail: "gh has no such account, so these run as the active account instead: \(detail)"
            )
        }

        let detail = assignments
            .map { "\($0.repoPath) as \($0.account)" }
            .joined(separator: ", ")
        return HealthCheckResult(id: "repositoryAccounts", title: title, state: .ok, detail: detail)
    }

    static func repositoryTokenProfilesCheck(
        assignments: [(repoPath: String, profileID: UUID)],
        availableProfiles: [GitHubTokenProfile]
    ) -> HealthCheckResult {
        let title = "Repository PAT profiles"
        let names = Dictionary(uniqueKeysWithValues: availableProfiles.map { ($0.id, $0.name) })
        let missing = assignments.filter { names[$0.profileID] == nil }
        if !missing.isEmpty {
            let detail = missing.map(\.repoPath).joined(separator: ", ")
            return HealthCheckResult(
                id: "repositoryTokenProfiles",
                title: title,
                state: .error,
                detail: "These repositories select a deleted or incomplete PAT profile: \(detail)"
            )
        }
        let detail = assignments.map { "\($0.repoPath) → \(names[$0.profileID]!)" }.joined(separator: ", ")
        return HealthCheckResult(id: "repositoryTokenProfiles", title: title, state: .ok, detail: detail)
    }

    /// Which account each repository's calls will run as. Routing is invisible otherwise: the
    /// operator has no way to tell whether a repository is about to be fetched by the account
    /// that can see it, and "not found" is the only symptom when it is not.
    static func repositoryRoutingCheck(routes: [(repoPath: String, account: String?, pinned: Bool)]) -> HealthCheckResult {
        let title = "Repository identities in use"
        guard !routes.isEmpty else {
            return HealthCheckResult(id: "repositoryRouting", title: title, state: .info, detail: "No repositories configured")
        }

        let detail = routes
            .map { route in
                guard let account = route.account else { return "\(route.repoPath) → gh's active account" }
                return "\(route.repoPath) → \(account)\(route.pinned ? " (pinned)" : "")"
            }
            .joined(separator: ", ")

        // Several accounts in play is the case worth seeing at a glance, since it is the one
        // where the active account alone would leave something invisible.
        let accounts = Set(routes.compactMap { $0.account })
        let state: HealthState = accounts.count > 1 ? .info : .ok
        return HealthCheckResult(id: "repositoryRouting", title: title, state: state, detail: detail)
    }

    static func providerCheck(id: String = "provider", title: String? = nil, name: String, executable: URL?, versionOutput: String?) -> HealthCheckResult {
        guard let executable else {
            return HealthCheckResult(id: id, title: title ?? name, state: .error, detail: "\(name) executable not found in PATH")
        }
        let version = versionOutput.map(versionString(from:)) ?? ""
        let detail = version.isEmpty ? executable.path : "\(version) at \(executable.path)"
        return HealthCheckResult(id: id, title: title ?? name, state: .ok, detail: detail)
    }

    static func identityCheck(_ identity: GitHubIdentity?) -> HealthCheckResult {
        guard let identity else {
            return HealthCheckResult(id: "identity", title: "GitHub identity", state: .warning, detail: "Not cached yet; \"Needs me\" cannot filter until a query with that involvement runs")
        }
        let age = Date().timeIntervalSince(identity.fetchedAt)
        let ageText = age < 3600 ? "\(Int(age / 60)) min ago" : age < 86_400 ? "\(Int(age / 3600)) h ago" : "\(Int(age / 86_400)) d ago"
        let teams = identity.teamSlugs.isEmpty ? "no teams (read:org scope missing?)" : "\(identity.teamSlugs.count) team\(identity.teamSlugs.count == 1 ? "" : "s")"
        return HealthCheckResult(id: "identity", title: "GitHub identity", state: identity.teamSlugs.isEmpty ? .warning : .ok, detail: "\(identity.login), \(teams), refreshed \(ageText)")
    }

    static func searchRootsCheck(roots: [String], existing: [String]) -> HealthCheckResult {
        guard !roots.isEmpty else {
            return HealthCheckResult(id: "roots", title: "Clone search folders", state: .warning,
                                     detail: "None configured; repositories need an explicit local clone path",
                                     fix: .addCloneFolder)
        }
        let missing = roots.filter { !existing.contains($0) }
        if missing.isEmpty {
            return HealthCheckResult(id: "roots", title: "Clone search folders", state: .ok, detail: roots.joined(separator: ", "))
        }
        return HealthCheckResult(id: "roots", title: "Clone search folders", state: .warning,
                                 detail: "Missing: \(missing.joined(separator: ", ")). Add the folder your clones are in.",
                                 fix: .addCloneFolder)
    }

    /// The configured path still works for reads through a redirect; posting uses the new name automatically
    static func movedCheck(repo: ConfiguredRepository, canonical: String) -> HealthCheckResult {
        HealthCheckResult(id: "moved-\(repo.id)", title: "\(repo.displayName) moved", state: .warning,
                          detail: "Configured as \(repo.repoPath); GitHub now calls it \(canonical). Reviews and posting follow the new name; rename the entry in Settings → Repositories to clear this")
    }

    static func cloneCheck(repo: ConfiguredRepository, resolved: ResolvedClone?, configuredProblem: String?) -> HealthCheckResult {
        let id = "clone-\(repo.repoPath)"
        if let resolved {
            let state: HealthState = resolved.note == nil ? .ok : .warning
            return HealthCheckResult(id: id, title: "\(repo.displayName) clone", state: state, detail: "\(resolved.path.path) (\(resolved.sourceDescription))")
        }
        if let configuredProblem {
            return HealthCheckResult(id: id, title: "\(repo.displayName) clone", state: .error, detail: "Configured path unusable: \(configuredProblem). Reviews fall back to the API")
        }
        return HealthCheckResult(id: id, title: "\(repo.displayName) clone", state: .warning,
                                 detail: "No clone found under the search folders; reviews run through the API and cost more",
                                 fix: .addCloneFolder)
    }

    static func slotsCheck(repo: ConfiguredRepository, summary: WorktreeSlotSummary?) -> HealthCheckResult {
        let id = "slots-\(repo.repoPath)"
        guard let summary else {
            return HealthCheckResult(id: id, title: "\(repo.displayName) worktrees", state: .warning, detail: "Could not list worktrees")
        }
        var parts = ["\(summary.existing) of \(summary.total) slots created", "\(summary.free) free"]
        if summary.leasedHere > 0 { parts.append("\(summary.leasedHere) in use here") }
        if summary.lockedElsewhere > 0 { parts.append("\(summary.lockedElsewhere) locked by another process") }
        if summary.stale > 0 { parts.append("\(summary.stale) stale lock\(summary.stale == 1 ? "" : "s")") }
        let state: HealthState
        if summary.stale > 0 { state = .warning }
        else if summary.free == 0 && summary.existing == summary.total { state = .warning }
        else { state = .ok }
        return HealthCheckResult(id: id, title: "\(repo.displayName) worktrees", state: state, detail: parts.joined(separator: " · "))
    }

    static func configurationCheck(providerType: PRReviewProviderType = PRReviewProviderSettings.appDefaultType()) -> HealthCheckResult {
        let dedupModel = ReviewDedupSettings.model(for: providerType)
        let dedup = ReviewDedupSettings.useModelPass
            ? "duplicate check on (\(ReviewModelSettings.label(for: dedupModel, provider: providerType)))"
            : "duplicate check off"
        let worktrees = ReviewWorktreeSettings.useWorktrees ? "worktrees on" : "worktrees off"
        let files = ReviewContextSettings.inlineChangedFiles ? "files inlined" : "files not inlined"
        return HealthCheckResult(
            id: "config", title: "Review configuration", state: .info,
            detail: [ReviewAgentContextSettings.summary, worktrees, files, dedup].joined(separator: " · ")
        )
    }

    /// "2.1.263 (Claude Code)" → "2.1.263"
    static func versionString(from output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(separator: " ").first.map(String.init) ?? trimmed
    }

    // MARK: Helpers

    private static func versionOutput(of executable: URL) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = ["--version"]
                ExecutableFinder.configureEnvironment(for: process)
                process.standardInput = FileHandle.nullDevice
                let out = Pipe()
                process.standardOutput = out
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }
}
