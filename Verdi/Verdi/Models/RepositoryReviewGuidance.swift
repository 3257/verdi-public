import Foundation

/// What a repository's reviews are based on beyond the compiled prompt, chosen per repository in
/// Settings → Repositories. Everything here is visible in the app and independent of whatever the
/// local Claude Code installation happens to carry.
struct RepositoryReviewGuidance: Codable, Equatable, Hashable, Sendable {
    /// Free-text rules for this repository, added to every agent prompt
    var instructions: String = ""
    /// Files whose contents are pasted into every prompt. A path from the repository root, e.g.
    /// "CLAUDE.md", is read at the merge base; an absolute or "~" path is a local file on this Mac.
    var files: [String] = []
    /// Overrides of the app-wide Agent Context; nil follows the app setting.
    /// Mind `InstructionFileScope.none` versus `Optional.none` when assigning: spell the scope out.
    var instructionFiles: InstructionFileScope?
    var loadMCPServers: Bool?
    var restrictTools: Bool?
    /// Overrides of Settings → Review → what the app reads for the agents; nil follows the app setting
    var readDescription: Bool?
    var readStackedPRs: Bool?
    /// Globs for the paths where a wrong change is costly. A PR that touches one is reviewed at
    /// least at the Large plan and High effort, with the security area on. Optional so that
    /// repositories saved before this field still decode.
    var riskPaths: [String]?

    var isEmpty: Bool {
        instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty
            && instructionFiles == nil && loadMCPServers == nil && restrictTools == nil
            && readDescription == nil && readStackedPRs == nil && (riskPaths ?? []).isEmpty
    }

    /// An absolute or home-relative path names a file on this Mac, never one in the PR's checkout
    static func isLocalPath(_ path: String) -> Bool {
        path.hasPrefix("/") || path.hasPrefix("~")
    }

    /// Paths as typed, one per line or comma separated, trimmed and de-duplicated
    static func parseFiles(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

/// The guidance as loaded for one review: the text plus the files that could be read
struct ReviewGuidanceSnapshot: Equatable, Sendable {
    var instructions: String = ""
    var files: [ReviewFileSnapshot] = []
    /// Requested files that were missing, binary or over the budget
    var omitted: [String] = []
    /// Requested files the PR adds or edits. Their base version is what the prompt carries.
    var changedByPR: [String] = []

    var isEmpty: Bool { instructions.isEmpty && files.isEmpty && omitted.isEmpty }

    /// Total bytes of guidance pasted into a prompt
    static let budget = 30_000

    /// Keeps files in the order given until the budget is spent; the rest are reported as omitted
    static func make(instructions: String, files: [ReviewFileSnapshot], unreadable: [String]) -> ReviewGuidanceSnapshot {
        var kept: [ReviewFileSnapshot] = []
        var omitted = unreadable
        var used = instructions.utf8.count
        for file in files {
            if used + file.contents.utf8.count <= budget {
                kept.append(file)
                used += file.contents.utf8.count
            } else {
                omitted.append(file.path)
            }
        }
        return ReviewGuidanceSnapshot(instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines), files: kept, omitted: omitted)
    }

    /// One line for the review log
    var summary: String {
        var parts: [String] = []
        if !instructions.isEmpty { parts.append("repository instructions") }
        if !files.isEmpty {
            parts.append("files " + files.map { file in
                let local = RepositoryReviewGuidance.isLocalPath(file.path) ? "local, " : ""
                return "\(file.path) (\(local)\(file.contents.utf8.count / 1000) KB)"
            }.joined(separator: ", "))
        }
        if !omitted.isEmpty { parts.append("could not include " + omitted.joined(separator: ", ")) }
        if !changedByPR.isEmpty {
            parts.append("the PR changes " + changedByPR.joined(separator: ", ") + " (base version used)")
        }
        return parts.joined(separator: " · ")
    }
}

/// Reads repository guidance files at the merge base, from the checkout (or GitHub when there is
/// none), and local guidance files from this Mac.
/// The PR head is untrusted: a PR could edit CLAUDE.md to tell reviewers to report nothing, and the
/// prompt tells agents to follow this guidance, so the PR's own version is never used as guidance.
enum ReviewGuidanceLoader {
    /// Local files keep the configured order among repository files and share the same budget
    static func load(_ guidance: RepositoryReviewGuidance?, context: ReviewCodeContext?, repoPath: String) async -> ReviewGuidanceSnapshot? {
        guard let guidance, !guidance.isEmpty else { return nil }
        let localPaths = guidance.files.filter(RepositoryReviewGuidance.isLocalPath)
        let repositoryPaths = guidance.files.filter { !RepositoryReviewGuidance.isLocalPath($0) }
        let untrusted = [context?.checkoutPath, context?.contextDirectory, ReviewWorktreePool.defaultRootDirectory]
        let local = readLocal(localPaths, outside: untrusted.compactMap { $0 })
        let repository = await repositoryVersions(repositoryPaths, context: context, repoPath: repoPath)
        return trusted(instructions: guidance.instructions, paths: guidance.files,
                       baseVersions: repository.versions.merging(local) { first, _ in first },
                       changedByPR: repository.changed)
    }

    /// Text of each local file that exists, fits the budget and lies outside every folder a PR
    /// can write to. Symbolic links are resolved first, so a link cannot point back into a checkout.
    static func readLocal(_ paths: [String], outside untrusted: [URL]) -> [String: String] {
        let blocked = untrusted.map { url in
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            return path.hasSuffix("/") ? path : path + "/"
        }
        var versions: [String: String] = [:]
        for path in paths {
            let url = URL(filePath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
            guard !blocked.contains(where: { (url.path + "/").hasPrefix($0) }),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? .max) <= ReviewGuidanceSnapshot.budget,
                  let data = try? Data(contentsOf: url), ChangedFileInliner.isLikelyText(data),
                  let text = String(data: data, encoding: .utf8) else { continue }
            versions[path] = text
        }
        return versions
    }

    /// Repository files at the merge base, and which of them the PR changes
    private static func repositoryVersions(
        _ paths: [String], context: ReviewCodeContext?, repoPath: String
    ) async -> (versions: [String: String], changed: Set<String>) {
        guard !paths.isEmpty else { return ([:], []) }
        if let root = context?.checkoutPath {
            guard let base = context?.mergeBaseSha else { return ([:], []) }
            var baseVersions: [String: String] = [:]
            var headVersions: [String: String] = [:]
            for path in paths {
                if let text = try? await ReviewWorktreePool.gitAsync(["show", "\(base):\(path)"], in: root),
                   ChangedFileInliner.isLikelyText(Data(text.utf8)) {
                    baseVersions[path] = text
                }
                headVersions[path] = ChangedFileInliner.readContainedFile(path, in: root)
                    .flatMap { String(data: $0, encoding: .utf8) }
            }
            return (baseVersions, Set(paths.filter { headVersions[$0] != baseVersions[$0] }))
        }
        if let dir = context?.contextDirectory, let ref = context?.mergeBaseSha ?? context?.baseBranch {
            // A separate folder, so base copies never replace the head copies agents read under files/
            let fetched = await ChangedFileInliner.fetchFromGitHub(
                paths: paths, repoPath: repoPath, sha: ref, into: dir.appending(path: "guidance-base")
            )
            let baseVersions = Dictionary(
                fetched.inlined.map { ($0.path, $0.contents) }, uniquingKeysWith: { first, _ in first }
            )
            return (baseVersions, Set(paths.filter { context?.changedFiles.contains($0) == true }))
        }
        return ([:], [])
    }

    /// The base versions in the configured order. A file missing at the base (one the PR adds) is
    /// omitted; files the PR changes are named so the prompt can treat those edits as code under review.
    static func trusted(
        instructions: String, paths: [String], baseVersions: [String: String], changedByPR: Set<String>
    ) -> ReviewGuidanceSnapshot {
        let files = paths.compactMap { path in baseVersions[path].map { ReviewFileSnapshot(path: path, contents: $0) } }
        var snapshot = ReviewGuidanceSnapshot.make(
            instructions: instructions, files: files, unreadable: paths.filter { baseVersions[$0] == nil }
        )
        snapshot.changedByPR = paths.filter { changedByPR.contains($0) }
        return snapshot
    }
}
