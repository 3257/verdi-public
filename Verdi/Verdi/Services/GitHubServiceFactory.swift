import Foundation

/// Returns the GitHub service. In the fixture binary (`FIXTURE_RUNTIME`) an active
/// fixture context serves generated JSON instead of touching gh/REST; production
/// always builds the real service.
enum GitHubServiceFactory {
    static func make(credentialStore: CredentialStoreProtocol, repoPath: String) -> GitHubServiceWrapper {
#if FIXTURE_RUNTIME
        if FixtureContext.shared?.isActive == true {
            let fakeService = FakeGitHubService(credentialStore: credentialStore, repoPath: repoPath)
            return GitHubServiceWrapper(
                listPRs: { query in try await fakeService.listPRs(query: query) },
                verifyRepository: { path in try await fakeService.verifyRepository(path) },
                fetchDetail: { item in try await fakeService.fetchDetail(for: item) },
                fetchPRFate: { _, _ in nil },
                fetchBranches: { _ in [Branch(name: "main", isDefault: true), Branch(name: "develop")] },
                postPRComment: { _, _, _ in },
                postInlineComment: { _, _, _, _, _, _ in },
                postReview: { _, _, _, _, _, _ in }
            )
        }
#endif
        let realService = GitHubService(credentialStore: credentialStore, repoPath: repoPath)
        return GitHubServiceWrapper(
            listPRs: { query in try await realService.listPRs(query: query) },
            verifyRepository: { path in try await realService.verifyRepository(path) },
            fetchDetail: { item in try await realService.fetchDetail(for: item) },
            fetchPRFate: { _, _ in nil },
            fetchBranches: { _ in [Branch(name: "main", isDefault: true), Branch(name: "develop")] },
            postPRComment: { _, _, _ in },
            postInlineComment: { _, _, _, _, _, _ in },
            postReview: { _, _, _, _, _, _ in }
        )
    }
}
