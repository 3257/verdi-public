import Foundation

/// DEBUG-only: Serves GitHub data from fixture JSON files.
/// Reads from: <fixtureRoot>/github/<owner>__<repo>/
///   pr-list.json       — PR listing response
///   pr-<number>.json    — PR detail (view) response
///   branches.json       — Branch listing
///   fate-<number>.json   — PR fate response
/// Posts and mutations are recorded in operations.jsonl and return success.
final class FakeGitHubService: @unchecked Sendable {
    private let credentialStore: CredentialStoreProtocol
    private let repoPath: String
    private let fixtureDir: URL

    init(credentialStore: CredentialStoreProtocol, repoPath: String) {
        self.credentialStore = credentialStore
        self.repoPath = repoPath
        let safeRepo = repoPath.replacingOccurrences(of: "/", with: "__")
        self.fixtureDir = (FixtureContext.shared?.fixtureRoot ?? URL(fileURLWithPath: "/"))
            .appendingPathComponent("github")
            .appendingPathComponent(safeRepo)
    }

    enum FixtureError: Error, LocalizedError {
        case missingRepo
        var errorDescription: String? {
            switch self {
            case .missingRepo: return "GitHub repository not configured. Set it in Settings (e.g., owner/repo)"
            }
        }
    }

    private func loadJSON<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        let url = fixtureDir.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func listPRs(query: ParsedQuery) async throws -> [WorkItem] {
        FixtureEvidence.record("gh.listPRs", [
            "repo": repoPath,
            "state": mapState(query.state),
            "involvement": "\(query.involvement)"
        ])

        // Load fixture PR list
        struct FixturePRList: Decodable {
            let prs: [FixturePR]
        }
        struct FixturePR: Decodable {
            let number: Int
            let title: String
            let author: String
            let createdAt: String
            let state: String
            let isDraft: Bool
            let headRefOid: String
            let url: String
        }

        guard let list: FixturePRList = loadJSON(FixturePRList.self, filename: "pr-list.json") else {
            return []
        }

        let items = list.prs.map { pr in
            WorkItem(
                id: "#\(pr.number)",
                title: pr.title,
                source: .github,
                author: pr.author,
                createdAt: ISO8601DateFormatter().date(from: pr.createdAt) ?? Date(),
                url: URL(string: pr.url)!,
                status: pr.state,
                description: nil,
                repoPath: repoPath,
                branch: nil
            )
        }

        return items
    }

    func verifyRepository(_ targetRepoPath: String) async throws -> GitHubRepositoryAccess {
        FixtureEvidence.record("gh.verifyRepository", ["repo": targetRepoPath])
        guard GitHubRepositoryVerificationCommand.arguments(repoPath: targetRepoPath) != nil else {
            throw GitHubRepositoryVerificationError.invalidRepositoryPath
        }
        let safeRepo = targetRepoPath.replacingOccurrences(of: "/", with: "__")
        let listPath = (FixtureContext.shared?.fixtureRoot ?? URL(fileURLWithPath: "/"))
            .appendingPathComponent("github")
            .appendingPathComponent(safeRepo)
            .appendingPathComponent("pr-list.json")
        guard FileManager.default.fileExists(atPath: listPath.path) else {
            throw GitHubRepositoryVerificationError.inaccessible
        }
        return GitHubRepositoryAccess(nameWithOwner: targetRepoPath, isPrivate: false)
    }

    func fetchDetail(for item: WorkItem) async throws -> WorkItemDetail {
        let prNumber = item.id.replacingOccurrences(of: "#", with: "")
        FixtureEvidence.record("gh.fetchDetail", ["repo": repoPath, "pr": prNumber])

        struct FixtureDetail: Decodable {
            let number: Int
            let title: String
            let body: String?
            let comments: [FixtureComment]
            let commits: [FixtureCommit]
        }
        struct FixtureComment: Decodable {
            let id: String
            let author: String
            let body: String
            let createdAt: String
        }
        struct FixtureCommit: Decodable {
            let sha: String
            let messageHeadline: String
            let committedDate: String
            let author: String
        }

        guard let detail: FixtureDetail = loadJSON(FixtureDetail.self, filename: "pr-\(prNumber).json") else {
            throw FixtureError.missingRepo
        }

        var history: [HistoryEntry] = []
        for c in detail.commits {
            history.append(HistoryEntry(
                date: ISO8601DateFormatter().date(from: c.committedDate) ?? Date(),
                author: c.author,
                field: "Commit",
                fromValue: nil,
                toValue: c.messageHeadline
            ))
        }

        let comments = detail.comments.map { c in
            Comment(
                id: c.id,
                author: c.author,
                date: ISO8601DateFormatter().date(from: c.createdAt) ?? Date(),
                body: c.body
            )
        }

        return WorkItemDetail(item: item.withDescription(detail.body), history: history, comments: comments)
    }

    static func fetchPRFate(prNumber: String, repoPath: String) async -> PRFate? {
        FixtureEvidence.record("gh.fetchPRFate", ["repo": repoPath, "pr": prNumber])
        // Fate is never auto-fetched in fixture mode; only explicit Refresh calls.
        return nil
    }

    static func fetchBranches(repoPath: String) async throws -> [Branch] {
        FixtureEvidence.record("gh.fetchBranches", ["repo": repoPath])
        return [Branch(name: "main", isDefault: true), Branch(name: "develop")]
    }

    static func postPRComment(prNumber: String, body: String, repoPath: String) async throws {
        FixtureEvidence.record("gh.postPRComment", ["repo": repoPath, "pr": prNumber, "bytes": String(body.utf8.count)])
    }

    static func postInlineComment(prNumber: String, body: String, file: String, line: Int, endLine: Int?, repoPath: String) async throws {
        FixtureEvidence.record("gh.postInlineComment", ["repo": repoPath, "pr": prNumber, "file": file, "line": String(line)])
    }

    static func postReview(prNumber: String, repoPath: String, commitSha: String, body: String, event: ReviewVerdict, comments: [ReviewInlineComment]) async throws {
        FixtureEvidence.record("gh.postReview", [
            "repo": repoPath,
            "pr": prNumber,
            "verdict": event.rawValue,
            "comments": String(comments.count)
        ])
    }

    private func mapState(_ state: ParsedQuery.QueryState) -> String {
        switch state {
        case .open: return "open"
        case .closed: return "closed"
        case .merged: return "merged"
        case .all: return "all"
        }
    }
}
