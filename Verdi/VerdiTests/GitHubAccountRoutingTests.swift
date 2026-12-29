import Testing
import Foundation
@testable import Verdi

/// Routing a call to the account that can actually see the repository, so browsing every
/// repository works without naming an account for each one.
@Suite("GitHub Account Routing Tests")
struct GitHubAccountRoutingTests {

    private static let personal = GitHubAccountRouter.Reach(login: "octocat", organisations: ["side-projects"])
    private static let work = GitHubAccountRouter.Reach(login: "octo-work", organisations: ["acme", "acme-labs"])

    // MARK: - Reach

    @Test("An account reaches its own login and its organisations")
    func reachCoversLoginAndOrgs() {
        #expect(Self.personal.reaches(owner: "octocat"))
        #expect(Self.personal.reaches(owner: "side-projects"))
        #expect(Self.personal.reaches(owner: "acme") == false)
    }

    @Test("Owners are compared case-insensitively, as GitHub treats them")
    func reachIgnoresCase() {
        #expect(Self.work.reaches(owner: "ACME"))
        #expect(Self.work.reaches(owner: "Octo-Work"))
    }

    // MARK: - Routing

    @Test("An organisation only one account belongs to routes to that account")
    func orgRoutesToItsAccount() {
        let reaches = [Self.personal, Self.work]
        #expect(GitHubAccountRouter.routedAccount(forOwner: "acme", reaches: reaches) == "octo-work")
        #expect(GitHubAccountRouter.routedAccount(forOwner: "side-projects", reaches: reaches) == "octocat")
    }

    @Test("A personal repository routes to the account whose login owns it")
    func personalRepoRoutesToItsOwner() {
        #expect(GitHubAccountRouter.routedAccount(forOwner: "octocat", reaches: [Self.personal, Self.work]) == "octocat")
    }

    @Test("An owner nobody reaches routes nowhere, leaving gh's active account alone")
    func unknownOwnerRoutesNowhere() {
        #expect(GitHubAccountRouter.routedAccount(forOwner: "stranger", reaches: [Self.personal, Self.work]) == nil)
    }

    @Test("An owner several accounts reach routes nowhere, since any of them would do")
    func ambiguousOwnerRoutesNowhere() {
        let both = GitHubAccountRouter.Reach(login: "octo-other", organisations: ["acme"])
        #expect(GitHubAccountRouter.routedAccount(forOwner: "acme", reaches: [Self.work, both]) == nil)
    }

    @Test("With one account, routing never fights the only session there is")
    func singleAccountRoutesOnlyWhatItReaches() {
        #expect(GitHubAccountRouter.routedAccount(forOwner: "acme", reaches: [Self.work]) == "octo-work")
        #expect(GitHubAccountRouter.routedAccount(forOwner: "elsewhere", reaches: [Self.work]) == nil)
    }

    // MARK: - Owners and organisation lists

    @Test("The owner is the part before the slash")
    func ownerIsParsed() {
        #expect(GitHubAccountRouter.owner(ofRepoPath: "acme/app") == "acme")
        #expect(GitHubAccountRouter.owner(ofRepoPath: "acme/app/extra") == "acme")
        #expect(GitHubAccountRouter.owner(ofRepoPath: "noslash") == nil)
        #expect(GitHubAccountRouter.owner(ofRepoPath: "/app") == nil)
        #expect(GitHubAccountRouter.owner(ofRepoPath: nil) == nil)
    }

    @Test("Organisation logins are read one per line, and prose is ignored")
    func organisationsAreParsed() {
        let output = "acme\nacme-labs\n\n"
        #expect(GitHubAccountRouter.parseOrganisations(from: output) == ["acme", "acme-labs"])
        #expect(GitHubAccountRouter.parseOrganisations(from: "gh: not logged in to any hosts").isEmpty)
    }

    // MARK: - What the operator is told when a diff cannot be fetched

    @Test("An unavailable diff names the repository, the account and the fix")
    func unavailableDiffExplainsItself() {
        let message = DiffFetcher.DiffFetchError.notVisibleMessage(repoPath: "acme/app", account: "octo-work")
        #expect(message.contains("acme/app"))
        #expect(message.contains("octo-work"))
        #expect(message.contains("Settings → Repositories"))
    }

    @Test("With no account routed it says the active one looked")
    func unavailableDiffWithoutAnAccount() {
        let message = DiffFetcher.DiffFetchError.notVisibleMessage(repoPath: "acme/app", account: nil)
        #expect(message.contains("active account"))
    }

    @Test("Both shapes of not-found are recognised, and other failures are left alone")
    func notFoundIsRecognised() {
        #expect(DiffFetcher.DiffFetchError.isNotFound("gh: HTTP 404: Not Found"))
        #expect(DiffFetcher.DiffFetchError.isNotFound("GraphQL: Could not resolve to a Repository with the name 'acme/app'."))
        #expect(DiffFetcher.DiffFetchError.isNotFound("error connecting to api.github.com") == false)
    }

    // MARK: - Reach snapshot during a refresh

    @Test("A refresh keeps the previous snapshot until its own result is stored")
    func refreshKeepsSnapshot() {
        let cache = GitHubAccountRouter.ReachCache()
        let first = UUID()
        cache.beginRefresh(id: first)
        cache.store([Self.work], id: first)

        let second = UUID()
        cache.beginRefresh(id: second)
        #expect(cache.value == [Self.work])

        cache.store([Self.personal], id: first)
        // A superseded refresh must not replace the snapshot
        #expect(cache.value == [Self.work])

        cache.store([Self.personal, Self.work], id: second)
        #expect(cache.value == [Self.personal, Self.work])
    }
}
