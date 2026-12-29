import AppKit
import SwiftUI

/// Asks for folders that hold git clones. Shared, because the Health pane offers the same fix
/// where the problem is noticed instead of sending people to look for this setting.
enum CloneFolderPicker {
    /// Returns the chosen folders, or an empty array when the panel is cancelled.
    @MainActor
    static func choose(completion: @escaping ([String]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Search Here"
        panel.message = "Choose folders that contain your git clones"
        SettingsFolderPanel.present(panel) { response in
            completion(response == .OK ? panel.urls.map(\.path) : [])
        }
    }
}

/// Folders scanned for clones of configured repositories (no per-repository path needed)
private struct CloneSearchRootsEditor: View {
    @State private var roots = LocalCloneSettings.searchRoots

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSearchableText("Look for local clones in")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            ForEach(roots, id: \.self) { root in
                HStack {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    SettingsSearchableText(root)
                        .font(AppTypography.font(.callout))
                    Spacer()
                    SettingsButton("Remove", systemImage: "minus.circle") { remove(root) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                SettingsButton("Add folder…", systemImage: "plus") { addFolder() }
                    .controlSize(.small)
                SettingsButton("Reset") { save(LocalCloneSettings.defaultRoots) }
                    .controlSize(.small)
                    .disabled(roots == LocalCloneSettings.defaultRoots)
            }
            SettingsSearchableText("Direct children and one level below are checked for a git clone whose origin matches the repository. A real clone is preferred over a worktree; ties go to the shallowest, then alphabetical, path.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }
    }

    private func remove(_ root: String) {
        save(roots.filter { $0 != root })
    }

    private func addFolder() {
        CloneFolderPicker.choose { chosen in
            guard !chosen.isEmpty else { return }
            LocalCloneSettings.addSearchRoots(chosen)
            roots = LocalCloneSettings.searchRoots
        }
    }

    private func save(_ newRoots: [String]) {
        roots = newRoots
        LocalCloneSettings.searchRoots = newRoots
    }
}

/// Toggles for the review worktree pool plus a cleanup action
struct ReviewWorktreeSettingsSection: View {
    @State private var useWorktrees = ReviewWorktreeSettings.useWorktrees
    @State private var recreateNext = ReviewWorktreeSettings.recreateForNextReview
    @State private var inlineChangedFiles = ReviewContextSettings.inlineChangedFiles
    @State private var readDescription = ReviewContextSettings.readDescription
    @State private var readStackedPRs = ReviewContextSettings.readStackedPRs
    @State private var cleanupMessage: String?
    @State private var isCleaning = false

    /// Repositories that can use worktrees
    private var reposWithClones: [ConfiguredRepository] {
        ConfigurationStore.shared.repositories.filter(\.hasLocalClone)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                SettingsToggle("Review in local worktrees when a repository has a local clone", isOn: $useWorktrees)
                    .toggleStyle(.switch)
                    .onChange(of: useWorktrees) { _, value in
                        ReviewWorktreeSettings.useWorktrees = value
                    }

                SettingsToggle("Paste changed files into every agent prompt (up to \(ReviewContextSettings.inlineFilesBudget / 1000) KB)", isOn: $inlineChangedFiles)
                    .toggleStyle(.switch)
                    .onChange(of: inlineChangedFiles) { _, value in
                        ReviewContextSettings.inlineChangedFiles = value
                    }
                SettingsSearchableText("Saves one model turn per file per agent. Files over \(ReviewContextSettings.perFileLimit / 1000) KB, binaries, and anything past the budget stay on disk for agents to read on demand.")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.secondary)

                SettingsToggle("Give agents the PR description with its screenshots and videos", isOn: $readDescription)
                    .toggleStyle(.switch)
                    .onChange(of: readDescription) { _, value in
                        ReviewContextSettings.readDescription = value
                    }
                SettingsSearchableText("Verdi downloads up to \(PRDescriptionEvidenceStager.maxImages) images and \(PRDescriptionEvidenceStager.maxVideos) videos from the description before a review, and saves \(PRDescriptionEvidenceStager.framesPerVideo) still frames of each video. Agents check them against the code. A repository can override this under Settings → Repositories → Review guidance. Images need a provider that can read them.")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.secondary)

                SettingsToggle("Give agents the stacked PRs directly below and above", isOn: $readStackedPRs)
                    .toggleStyle(.switch)
                    .onChange(of: readStackedPRs) { _, value in
                        ReviewContextSettings.readStackedPRs = value
                    }
                SettingsSearchableText("A stack is found through branch names: the open PR this one is based on, and up to \(PRStackStager.maxAbove) open PRs based on it. Verdi stages their diffs and descriptions as context. Findings stay on the reviewed PR. The review says which stacked PRs it read, and the written summary carries that line when you post it. A repository can override this under Settings → Repositories → Review guidance.")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.secondary)

                SettingsToggle("Recreate the worktree for the next review (one-off)", isOn: $recreateNext)
                    .toggleStyle(.switch)
                    .disabled(!useWorktrees)
                    .onChange(of: recreateNext) { _, value in
                        ReviewWorktreeSettings.recreateForNextReview = value
                    }

                CloneSearchRootsEditor()

                HStack {
                    SettingsSearchableText(reposWithClones.isEmpty
                         ? "No local clone found for any repository. Add a search folder above or set a path in the Repositories tab."
                         : "Local clones: \(reposWithClones.map(\.displayName).joined(separator: ", "))")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    SettingsButton("Unlock stale locks") {
                        Task { await unlockStale() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isCleaning || reposWithClones.isEmpty)
                    .help("Clear locks left by a crashed or killed review; live locks are untouched")
                    SettingsButton(isCleaning ? "Cleaning…" : "Remove idle worktrees") {
                        Task { await cleanup() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isCleaning || reposWithClones.isEmpty)
                }

                if let cleanupMessage {
                    SettingsSearchableText(cleanupMessage)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            SettingsLabel("Review Worktrees", systemImage: "arrow.triangle.branch")
        } footer: {
            SettingsSearchableText("Up to \(ReviewWorktreePool.maxSlotsPerRepository) worktrees per repository are pooled and reused. A slot on the same branch is only fetched and reset; a busy or locked slot is never touched. Locks are visible to other tools via git worktree list.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    private func unlockStale() async {
        isCleaning = true
        defer { isCleaning = false }
        let clones = reposWithClones.compactMap { repo in
            repo.resolvedClone.map { (clonePath: $0.path.path, repoPath: repo.repoPath) }
        }
        let result = await ReviewWorktreePool.shared.unlockStaleLocks(in: clones)
        cleanupMessage = "Unlocked \(result.unlocked) stale slot\(result.unlocked == 1 ? "" : "s") across \(result.repositories) repositor\(result.repositories == 1 ? "y" : "ies")"
    }

    private func cleanup() async {
        isCleaning = true
        defer { isCleaning = false }
        var removed = 0
        var failures: [String] = []
        for repo in reposWithClones {
            guard let clone = repo.resolvedClone?.path.path else { continue }
            do {
                removed += try await ReviewWorktreePool.shared.removeAll(clonePath: clone, repoPath: repo.repoPath)
            } catch {
                failures.append("\(repo.displayName): \(error.localizedDescription)")
            }
        }
        cleanupMessage = "Removed \(removed) idle worktree\(removed == 1 ? "" : "s")" + (failures.isEmpty ? "" : ". " + failures.joined(separator: "; "))
    }
}
