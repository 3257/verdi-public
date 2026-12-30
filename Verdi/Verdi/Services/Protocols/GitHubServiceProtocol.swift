import Foundation

/// Type-erased wrapper for GitHub service operations.
/// This avoids protocol conformance issues while still allowing fixture mode substitution.
struct GitHubServiceWrapper: Sendable {
    private let _listPRs: @Sendable (ParsedQuery) async throws -> [WorkItem]
    private let _verifyRepository: @Sendable (String) async throws -> GitHubRepositoryAccess
    private let _fetchDetail: @Sendable (WorkItem) async throws -> WorkItemDetail

    init(
        listPRs: @escaping @Sendable (ParsedQuery) async throws -> [WorkItem],
        verifyRepository: @escaping @Sendable (String) async throws -> GitHubRepositoryAccess,
        fetchDetail: @escaping @Sendable (WorkItem) async throws -> WorkItemDetail
    ) {
        self._listPRs = listPRs
        self._verifyRepository = verifyRepository
        self._fetchDetail = fetchDetail
    }

    func listPRs(query: ParsedQuery) async throws -> [WorkItem] {
        try await _listPRs(query)
    }

    func verifyRepository(_ repoPath: String) async throws -> GitHubRepositoryAccess {
        try await _verifyRepository(repoPath)
    }

    func fetchDetail(for item: WorkItem) async throws -> WorkItemDetail {
        try await _fetchDetail(item)
    }
}

/// Fixture-shared model aliases — the canonical shapes live nested in
/// `GitHubService` (main target). The fixture branch defined top-level
/// duplicates; alias them so Fake/Real wrappers share one type.
typealias ReviewVerdict = GitHubService.ReviewVerdict
typealias ReviewInlineComment = GitHubService.ReviewInlineComment
