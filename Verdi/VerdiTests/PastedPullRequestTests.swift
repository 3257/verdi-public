import Foundation
import Testing
@testable import Verdi

@Suite("Pasted pull request")
struct PastedPullRequestTests {

    @Test("A PR URL, with or without its scheme and with a tab after the number, names the PR",
          arguments: [
              "https://github.com/repo-owner/repo-a/pull/42",
              "  https://github.com/repo-owner/repo-a/pull/42/files?w=1  ",
              "github.com/repo-owner/repo-a/pull/42#discussion_r1",
              "http://www.github.com/repo-owner/repo-a/pull/42/commits",
              "repo-owner/repo-a#42"
          ])
    func parsesLinks(text: String) throws {
        let link = try #require(PullRequestLink(text))

        #expect(link.repoPath == "repo-owner/repo-a")
        #expect(link.number == "42")
        #expect(link.url.absoluteString == "https://github.com/repo-owner/repo-a/pull/42")
    }

    @Test("Text that is not a PR link offers nothing",
          arguments: [
              "", "42", "#42", "repo-a#42", "Review the PR", "https://github.com/repo-owner/repo-a",
              "https://github.com/repo-owner/repo-a/issues/42", "https://example.com/o/r/pull/42",
              "https://github.com/repo-owner/repo-a/pull/42 and more"
          ])
    func rejectsOtherText(text: String) {
        #expect(PullRequestLink(text) == nil)
    }

    @Test("The configured spelling of a repository wins over the pasted one")
    func repositorySpelling() throws {
        let link = try #require(PullRequestLink("https://github.com/Repo-Owner/REPO-A/pull/1"))

        func resolved(_ configured: [String], _ reviews: [ReviewedPR]) -> String {
            PastedPullRequest.repoPath(for: link, configured: configured, reviews: reviews)
        }

        #expect(resolved(["repo-owner/repo-a"], []) == "repo-owner/repo-a")
        #expect(resolved([], [review(number: "1")]) == "repo-owner/repo-a")
        #expect(resolved(["other/repo"], []) == "Repo-Owner/REPO-A")
    }

    @Test("A running review wins, then the newest saved review, else the PR is new")
    func states() {
        let newest = review(number: "7", title: "Newest")
        let reviews = [newest, review(number: "7", title: "Older"), review(number: "8")]

        func state(_ number: String, in repoPath: String = "repo-owner/repo-a",
                   running: Bool = false) -> PastedPullRequest.State {
            PastedPullRequest.state(number: number, repoPath: repoPath, reviews: reviews, isRunning: running)
        }

        #expect(state("7", running: true) == .running)
        #expect(state("7") == .reviewed(newest))
        #expect(state("9") == .new)
        #expect(state("7", in: "repo-owner/repo-b") == .new)
    }

    @Test("The palette row says what Return will do")
    func itemWording() {
        func item(_ state: PastedPullRequest.State) -> CommandPaletteItem {
            PastedPullRequest.item(number: "7", repoPath: "repo-owner/repo-a", state: state,
                                   providerName: "Claude Code") {}
        }

        #expect(item(.new).title == "Review repo-owner/repo-a#7")
        #expect(item(.new).subtitle == "With Claude Code")
        #expect(item(.running).title == "Show the review of repo-owner/repo-a#7")
        #expect(item(.reviewed(review(number: "7", title: "Fixture PR"))).title == "Review repo-owner/repo-a#7…")
        #expect(item(.reviewed(review(number: "7", title: "Fixture PR"))).subtitle == "Already reviewed: Fixture PR")
        #expect(item(.new).section == .pullRequest)
    }

    @Test("The PR's title and author are read from gh's JSON")
    func summary() throws {
        let json = Data(#"{"author":{"id":"U_1","is_bot":false,"login":"user1","name":""},"title":"Fixture"}"#.utf8)

        let summary = try #require(GitHubService.parsePRSummary(json))
        #expect(summary.title == "Fixture")
        #expect(summary.author == "user1")
        #expect(summary.headSha == nil)
        let withHead = Data(#"{"author":{"login":"user1"},"title":"T","headRefOid":"abc123"}"#.utf8)
        #expect(GitHubService.parsePRSummary(withHead)?.headSha == "abc123")
        #expect(GitHubService.parsePRSummary(Data("{}".utf8)) == nil)
    }

    private func review(number: String, title: String = "Fixture") -> ReviewedPR {
        ReviewedPR(prNumber: number, prTitle: title,
                   prURL: URL(string: "https://github.com/repo-owner/repo-a/pull/\(number)")!,
                   repoPath: "repo-owner/repo-a", author: "user1",
                   reviewedAt: Date(timeIntervalSince1970: 1_790_000_000),
                   reviewFilePath: "pr-\(number).md", commitSha: nil)
    }
}
