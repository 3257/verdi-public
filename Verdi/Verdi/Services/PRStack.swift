import Foundation

/// Another open PR in the same stack as the reviewed one, found through branch names
struct StackedPR: Codable, Equatable, Sendable, Identifiable {
    enum Relation: String, Codable, Sendable {
        /// The reviewed PR's base branch is this PR's head branch
        case below
        /// This PR's base branch is the reviewed PR's head branch
        case above
    }

    var number: Int
    var title: String
    var relation: Relation

    var id: Int { number }
}

/// The reviewed PR's neighbours in its stack, with their diffs staged for the agents. Agents run
/// without `gh`, so the app lists the open PRs, picks the neighbours and writes their diffs
/// beside the reviewed PR's own before a review starts.
struct ReviewStackContext: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var pullRequest: StackedPR
        /// The author's description, shortened; untrusted like the reviewed PR's own
        var description: String
        /// Name inside `directory`; nil when the diff could not be fetched or staged
        var diffFile: String?
        var diffWasShortened = false
    }

    var entries: [Entry]
    var directory: URL?

    var pullRequests: [StackedPR] { entries.map(\.pullRequest) }
}

extension [StackedPR] {
    /// "#12 (below) and #14 (above)"
    var stackList: String {
        map { "#\($0.number) (\($0.relation.rawValue))" }.formatted(.list(type: .and))
    }

    /// The line a review shows and, with the written summary, posts
    var stackNotice: String {
        "Also read stacked PR\(count == 1 ? "" : "s") \(stackList)."
    }

    /// The notice as a blockquote before the review text, where the size notice also goes
    var stackNote: String {
        isEmpty ? "" : "> **Stack:** this review also read the stacked PR\(count == 1 ? "" : "s") \(stackList). "
            + "Its findings are on this PR only.\n\n"
    }
}

enum PRStackStager {
    static let folderName = "stack"
    /// PRs above the reviewed one that are read; a branch rarely has more children
    static let maxAbove = 3
    /// Characters of one stacked diff kept on disk
    static let diffLimit = 200_000
    /// Characters of one stacked PR's description pasted into the prompt
    static let descriptionLimit = 1_500

    /// An open PR as `gh pr list` reports it
    struct OpenPR: Decodable, Equatable, Sendable {
        var number: Int
        var title: String
        var headRefName: String
        var baseRefName: String
        var body: String?
        var isCrossRepository: Bool?
    }

    struct Dependencies: Sendable {
        /// The repository's open PRs ("owner/repo"); nil when the listing fails
        var listOpen: @Sendable (String) async -> [OpenPR]?
        /// A PR's diff (number, "owner/repo")
        var fetchDiff: @Sendable (String, String) async throws -> String

        static let live = Dependencies(
            listOpen: { await PRStackStager.listOpen(repoPath: $0) },
            fetchDiff: { try await DiffFetcher.fetchDiff(prNumber: $0, repoPath: $1) }
        )
    }

    /// The PR directly below and the PRs directly above, lowest number first. A PR from a fork
    /// is left out: its branch names say nothing about this repository's branches.
    static func neighbours(of prNumber: String, headBranch: String, baseBranch: String,
                           in open: [OpenPR]) -> [(pr: OpenPR, relation: StackedPR.Relation)] {
        let others = open.filter { String($0.number) != prNumber && $0.isCrossRepository != true }
            .sorted { $0.number < $1.number }
        let below = others.first { $0.headRefName == baseBranch }.map { [($0, StackedPR.Relation.below)] } ?? []
        let above = others.filter { $0.baseRefName == headBranch }.prefix(maxAbove)
            .map { ($0, StackedPR.Relation.above) }
        return below + above
    }

    /// Removes the diffs a previous review left in a reused worktree slot; never follows a link
    static func clear(in contextDirectory: URL) {
        try? FileManager.default.removeItem(at: contextDirectory.appending(path: folderName))
    }

    /// Finds the stack and stages each neighbour's diff under `<contextDirectory>/stack`.
    /// Returns nil when the PR has no open neighbour or the listing fails.
    static func stage(
        prNumber: String, repoPath: String, headBranch: String, baseBranch: String,
        into contextDirectory: URL?, dependencies: Dependencies = .live
    ) async -> ReviewStackContext? {
        guard let open = await dependencies.listOpen(repoPath) else { return nil }
        let found = neighbours(of: prNumber, headBranch: headBranch, baseBranch: baseBranch, in: open)
        guard !found.isEmpty else { return nil }

        var directory: URL?
        if let contextDirectory {
            clear(in: contextDirectory)
            let folder = contextDirectory.appending(path: folderName)
            if (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil {
                directory = folder
            }
        }
        let diffs = await withTaskGroup(of: (Int, String?).self) { group in
            for item in found {
                group.addTask {
                    (item.pr.number, try? await dependencies.fetchDiff(String(item.pr.number), repoPath))
                }
            }
            return await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        var context = ReviewStackContext(entries: [], directory: directory)
        for item in found {
            var entry = ReviewStackContext.Entry(
                pullRequest: StackedPR(number: item.pr.number, title: item.pr.title, relation: item.relation),
                description: String((item.pr.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(descriptionLimit))
            )
            if let directory, let diff = diffs[item.pr.number], !diff.isEmpty {
                let name = "pr-\(item.pr.number).diff"
                entry.diffWasShortened = diff.count > diffLimit
                let text = entry.diffWasShortened ? String(diff.prefix(diffLimit)) : diff
                let file = directory.appending(path: name)
                if (try? Data(text.utf8).write(to: file, options: .withoutOverwriting)) != nil {
                    entry.diffFile = name
                }
            }
            context.entries.append(entry)
        }
        return context
    }

    private static func listOpen(repoPath: String) async -> [OpenPR]? {
        guard let ghPath = ExecutableFinder.find("gh") else { return nil }
        let process = Process()
        process.executableURL = ghPath
        process.arguments = ["pr", "list", "--repo", repoPath, "--state", "open", "--limit", "200",
                             "--json", "number,title,headRefName,baseRefName,body,isCrossRepository"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        guard let output = try? await AsyncProcessRunner.shared.run(process), output.status == 0 else { return nil }
        return try? JSONDecoder().decode([OpenPR].self, from: output.stdout)
    }
}
