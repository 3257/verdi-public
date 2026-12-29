import Foundation

/// The review threads of one PR, as one GraphQL request returns them
struct PRReviewThreads: Equatable, Sendable {
    var state: PRFate.State
    var threads: [ReviewThreadRecord]
    var isTruncated: Bool

    static let query = """
    query($owner: String!, $name: String!, $number: Int!) { \
    repository(owner: $owner, name: $name) { pullRequest(number: $number) { \
    state reviewThreads(first: 100) { pageInfo { hasNextPage } nodes { isResolved isOutdated \
    comments(first: 30) { pageInfo { hasNextPage } nodes { databaseId body author { login __typename } } } } } } } }
    """

    static func fetch(repoPath: String, prNumber: String) async -> PRReviewThreads? {
        let parts = repoPath.split(separator: "/")
        guard parts.count == 2, let number = Int(prNumber),
              let text = await GitHubIdentityStore.runGH([
                  "api", "graphql",
                  "-f", "owner=\(parts[0])", "-f", "name=\(parts[1])", "-F", "number=\(number)",
                  "-f", "query=\(query)"
              ], repoPath: repoPath) else { return nil }
        return parse(Data(text.utf8))
    }

    static func parse(_ data: Data) -> PRReviewThreads? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pullRequest = ((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"]
                as? [String: Any],
              let state = (pullRequest["state"] as? String).flatMap({ PRFate.State(rawValue: $0.lowercased()) }),
              let connection = pullRequest["reviewThreads"] as? [String: Any] else { return nil }
        var truncated = hasNextPage(connection)
        let threads = nodes(connection).map { node -> ReviewThreadRecord in
            let comments = node["comments"] as? [String: Any] ?? [:]
            truncated = truncated || hasNextPage(comments)
            return ReviewThreadRecord(
                isResolved: node["isResolved"] as? Bool ?? false,
                isOutdated: node["isOutdated"] as? Bool ?? false,
                comments: nodes(comments).map { comment in
                    let author = comment["author"] as? [String: Any]
                    let login = author?["login"] as? String
                    return ReviewThreadRecord.Comment(
                        databaseId: comment["databaseId"] as? Int,
                        login: login,
                        isBot: author?["__typename"] as? String == "Bot" || login?.hasSuffix("[bot]") == true,
                        body: comment["body"] as? String ?? ""
                    )
                }
            )
        }
        return PRReviewThreads(state: state, threads: threads, isTruncated: truncated)
    }

    private static func nodes(_ connection: [String: Any]) -> [[String: Any]] {
        connection["nodes"] as? [[String: Any]] ?? []
    }

    private static func hasNextPage(_ connection: [String: Any]) -> Bool {
        (connection["pageInfo"] as? [String: Any])?["hasNextPage"] as? Bool ?? false
    }
}

/// Reads back what authors did with posted findings once a PR is merged or closed: one GraphQL
/// request per PR, shared by every review of it. A settled PR is read once; the Insights button
/// reads them all again.
@MainActor
enum PostedFindingOutcomeHarvester {
    /// gh processes at a time, as for the fate refresher
    static let concurrencyLimit = 3

    typealias Fetcher = @Sendable (_ repoPath: String, _ prNumber: String) async -> PRReviewThreads?
    typealias PosterLookup = @Sendable (_ repoPath: String) async -> String?

    /// Returns how many reviews got new outcomes
    @discardableResult
    static func harvest(
        store: ReviewedPRStore,
        force: Bool = false,
        now: Date = Date(),
        poster: @escaping PosterLookup = { repoPath in
            await Task.detached(priority: .utility) {
                GitHubAccountRouter.account(forRepoPath: repoPath) ?? GitHubIdentityStore.current()?.login
            }.value
        },
        fetcher: @escaping Fetcher = { await PRReviewThreads.fetch(repoPath: $0, prNumber: $1) }
    ) async -> Int {
        let candidates = store.reviewedPRs.filter { review in
            guard !review.postedRecommendationIds.isEmpty, review.fate?.isSettled == true else { return false }
            let saved = store.postedFindingOutcomes(for: review)
            return force || saved == nil || saved?.prState == .open
        }
        let pullRequests = Dictionary(grouping: candidates) { PRKey(repoPath: $0.repoPath, prNumber: $0.prNumber) }
        guard !pullRequests.isEmpty else { return 0 }

        var fetched: [Fetched] = []
        await withTaskGroup(of: Fetched?.self) { group in
            var iterator = pullRequests.keys.makeIterator()
            func startNext() {
                guard let key = iterator.next() else { return }
                group.addTask {
                    async let threads = fetcher(key.repoPath, key.prNumber)
                    async let login = poster(key.repoPath)
                    guard let threads = await threads else { return nil }
                    return Fetched(key: key, threads: threads, poster: await login)
                }
            }
            for _ in 0..<concurrencyLimit { startNext() }
            while let result = await group.next() {
                if let result { fetched.append(result) }
                startNext()
            }
        }

        var updated = 0
        for item in fetched {
            let threads = item.threads
            for review in pullRequests[item.key] ?? [] {
                let findings = await Task.detached(priority: .utility) { [store] in
                    let content = (try? String(contentsOf: store.reviewFilePath(for: review), encoding: .utf8)) ?? ""
                    return RecommendationParser.parse(from: content)
                }.value
                let outcomes = PostedFindingOutcomeMatcher.outcomes(
                    review: review, findings: findings, threads: threads.threads,
                    poster: item.poster, prIsOpen: threads.state == .open
                )
                let record = PostedFindingOutcomes(checkedAt: now, prState: threads.state, outcomes: outcomes,
                                                   isTruncated: threads.isTruncated)
                do {
                    try store.savePostedFindingOutcomes(record, for: review)
                    updated += 1
                } catch {
                    Logger.error("Outcomes",
                                 "Could not save finding outcomes for #\(review.prNumber) in \(review.repoPath)",
                                 error: error)
                }
            }
        }
        return updated
    }

    private struct PRKey: Hashable, Sendable {
        let repoPath: String
        let prNumber: String
    }

    private struct Fetched: Sendable {
        let key: PRKey
        let threads: PRReviewThreads
        let poster: String?
    }
}

extension ReviewedPRStore {
    /// What authors did with the review's posted findings, as last read from GitHub; nil until read.
    /// A synchronous disk read: call it off the render path.
    nonisolated func postedFindingOutcomes(for review: ReviewedPR) -> PostedFindingOutcomes? {
        let url = PostedFindingOutcomes.url(forReviewFile: reviewFilePath(for: review))
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PostedFindingOutcomes.load(from: data)
    }

    /// Replaces the whole file: every read recomputes all of a review's outcomes, so there is
    /// nothing to merge and an atomic write cannot lose an update.
    nonisolated func savePostedFindingOutcomes(_ outcomes: PostedFindingOutcomes, for review: ReviewedPR) throws {
        let url = PostedFindingOutcomes.url(forReviewFile: reviewFilePath(for: review))
        try outcomes.encoded().write(to: url, options: .atomic)
    }
}

/// Every settled outcome on disk, by finding id, for review memory. Reads one small file per
/// review with posted findings, so callers run it off the main actor.
enum PostedFindingOutcomeIndex {
    nonisolated static func outcomes(in reviews: [ReviewedPR], store: ReviewedPRStore) -> [UUID: PostedFindingOutcome] {
        var index: [UUID: PostedFindingOutcome] = [:]
        for review in reviews where !review.postedRecommendationIds.isEmpty && review.fate?.isSettled == true {
            guard let saved = store.postedFindingOutcomes(for: review), saved.prState != .open else { continue }
            for outcome in saved.outcomes { index[outcome.findingId] = outcome }
        }
        return index
    }

    /// The same index for a view, read off the main actor
    @MainActor
    static func load(store: ReviewedPRStore) async -> [UUID: PostedFindingOutcome] {
        let reviews = store.reviewedPRs
        return await Task.detached(priority: .utility) { outcomes(in: reviews, store: store) }.value
    }
}
