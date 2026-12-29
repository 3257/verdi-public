import Foundation
import Testing
@testable import Verdi

@Suite("GitHub repository verification")
struct GitHubRepositoryVerificationTests {
    @Test("Builds a read-only gh command for owner/repository paths")
    func commandArguments() {
        #expect(GitHubRepositoryVerificationCommand.arguments(repoPath: "octocat/hello-world") == [
            "repo", "view", "octocat/hello-world", "--json", "nameWithOwner,isPrivate"
        ])
        #expect(GitHubRepositoryVerificationCommand.arguments(repoPath: "owner/") == nil)
        #expect(GitHubRepositoryVerificationCommand.arguments(repoPath: "owner/repo/extra") == nil)
        #expect(GitHubRepositoryVerificationCommand.arguments(repoPath: "owner/repo name") == nil)
    }

    @Test("Parses repository visibility without retaining raw process output")
    func accessResponse() throws {
        let data = Data(#"{"nameWithOwner":"octocat/hello-world","isPrivate":true}"#.utf8)
        let access = try GitHubRepositoryAccessParser.parse(data)
        #expect(access.nameWithOwner == "octocat/hello-world")
        #expect(access.isPrivate)
    }

    @Test("Rejects malformed or unsafe repository responses")
    func invalidResponses() {
        #expect(throws: GitHubRepositoryVerificationError.invalidResponse) {
            try GitHubRepositoryAccessParser.parse(Data("not json".utf8))
        }
        #expect(throws: GitHubRepositoryVerificationError.invalidResponse) {
            try GitHubRepositoryAccessParser.parse(Data(#"{"nameWithOwner":"owner/repo/extra","isPrivate":false}"#.utf8))
        }
    }

    @Test("Classifies scope failures without retaining GitHub error output")
    func failureClassification() {
        #expect(GitHubRepositoryVerificationError.from(stderr: "HTTP 404: Not Found") == .inaccessible)
        #expect(GitHubRepositoryVerificationError.from(stderr: "The token is missing required scopes") == .insufficientPermissions)
        #expect(GitHubRepositoryVerificationError.from(stderr: "Resource not accessible by integration") == .insufficientPermissions)
        #expect(GitHubRepositoryVerificationError.inaccessible.errorDescription == "Check the repository name, visibility and your GitHub account access.")
        #expect(GitHubRepositoryVerificationError.insufficientPermissions.errorDescription == "Check your GitHub account access and gh scopes.")
    }
}

// MARK: - Duplicate Repository Paths

@Suite("Duplicate repository paths")
@MainActor
struct DuplicateRepositoryPathTests {
    @Test("A repository path already configured is a duplicate, whatever its case")
    func duplicateRepositoryPath() {
        let existing = ConfiguredRepository(displayName: "App", owner: "Owner", repoName: "App")
        #expect(ConfigurationStore.duplicate(of: "owner/app", excluding: nil, in: [existing])?.id == existing.id)
        #expect(ConfigurationStore.duplicate(of: " OWNER/APP ", excluding: nil, in: [existing]) != nil)
        #expect(ConfigurationStore.duplicate(of: "owner/app", excluding: existing.id, in: [existing]) == nil,
                "Editing a repository does not conflict with itself")
        #expect(ConfigurationStore.duplicate(of: "owner/other", excluding: nil, in: [existing]) == nil)
    }

    @Test("Health checks survive a repository configured twice")
    func providersMapToleratesDuplicates() {
        let first = ConfiguredRepository(displayName: "First", owner: "o", repoName: "r")
        let second = ConfiguredRepository(displayName: "Second", owner: "o", repoName: "r")
        var calls = 0
        let map = HealthChecker.providersByRepoPath([first, second]) { path -> String in
            calls += 1
            return "\(path)#\(calls)"
        }
        #expect(map == ["o/r": "o/r#1"])
    }
}
