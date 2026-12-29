import Foundation
import Testing
@testable import Verdi

/// Token used to locate the test bundle's resources without a test host.
private final class FixtureSchemaBundleToken {}

/// Phase 3: schema and mapping tests for the fixture data layer. Inline payloads
/// mirror `scripts/generate_fixtures.py` output so generator and app drift apart loudly.
struct FixtureSchemaTests {
    @Test("Generated fixture stores decode with the application's real models")
    func generatedStoresDecode() throws {
        // The ui-smoke seed is generated into the test bundle by a build phase. Reading the
        // repository from inside the sandboxed test process is denied by macOS (EPERM), so the
        // test validates the same build-generated output the app and UI tests load.
        let root = try #require(Bundle(for: FixtureSchemaBundleToken.self).resourceURL?
            .appendingPathComponent("VerdiUISmokeSeed/ui-smoke"))
        let store = root.appending(path: "store/Verdi")
        func data(_ name: String) throws -> Data { try Data(contentsOf: store.appending(path: name)) }
        let repositories = try StorageSchema.decode([ConfiguredRepository].self,
            from: data("repositories.json"), version: 1)
        #expect(repositories.map(\.repoPath) == ["fixture/repo-a", "fixture/repo-b"])
        #expect(repositories.allSatisfy { $0.isEnabled })
        #expect(repositories.map(\.severityScheme) == [.standard, .copilot])
        #expect(try StorageSchema.decode([SavedQuery].self, from: data("savedQueries.json"), version: 1).count == 2)
        let reviews = try StorageSchema.decode([ReviewedPR].self, from: data("reviewedPRs.json"), version: 1)
        #expect(reviews.count == 6)
        for review in reviews {
            #expect(review.conversation?.commentCount == 9)
            #expect(review.conversation?.diffThreads.count == 3)
            #expect(review.conversation?.threads.flatMap(\.comments).contains { $0.authorKind == .bot } == true)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "reviews/\(review.reviewFilePath)").path))
            let diffURL = root.appending(path: "github/\(review.repoPath.replacingOccurrences(of: "/", with: "__"))/diff-\(review.prNumber).patch")
            let files = DiffParser.parse(try String(contentsOf: diffURL, encoding: .utf8))
            #expect(Set(files.map(\.displayPath)) == Set([
                "src/shared\(review.prNumber).swift",
                "src/unique\(review.prNumber)a.swift",
                "src/unique\(review.prNumber)b.swift"
            ]))
            #expect(files.allSatisfy { !$0.hunks.isEmpty })
        }
        #expect(try StorageSchema.decode([ReviewNote].self, from: data("reviewNotes.json"), version: 1).count == 3)
        #expect(try StorageSchema.decode([ReviewPreset].self, from: data("reviewPresets.json"), version: 1).count == 1)
        let eventDecoder = JSONDecoder()
        eventDecoder.dateDecodingStrategy = .iso8601
        let events = try StorageSchema.decode([WatcherEvent].self,
            from: data("watcherEvents.json"), version: 1, decoder: eventDecoder)
        #expect(events.count == 6)
        #expect(Set(events.map(\.kind)) == [.reviewed, .needsYou, .notReady, .oversized, .failed])
        #expect(events.filter { $0.reviewId != nil }.count == 2)
    }

    private func decode(_ string: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any] ?? [:]
    }

    private func decodeReviewedPR(_ json: String) throws -> ReviewedPR {
        let data = Data(json.utf8)
        return try JSONDecoder().decode(ReviewedPR.self, from: data)
    }

    @Test func reviewedPRSeedDecodes() throws {
        let entry = """
        {"id":"50000000-0000-0000-0000-000000000001","prNumber":"1","prTitle":"PR #1","prURL":"https://github.com/fixture/repo-a/pull/1","repoPath":"fixture/repo-a","author":"user1","reviewedAt":727056000.0,"reviewFilePath":"pr-1-repo-a-20240115.md","commitSha":"abc0001","postedRecommendationIds":[],"fate":{"state":"merged","mergedAt":727488000.0,"closedAt":null,"checkedAt":728208000.0},"usage":{"costUSD":0.02,"inputTokens":4000,"outputTokens":1000,"turns":3,"models":["fake-fable-1"]}}
        """
        let review = try decodeReviewedPR(entry)
        #expect(review.prNumber == "1")
        #expect(review.fate?.state == .merged)
        #expect(review.usage?.turns == 3)
        #expect(review.commitSha == "abc0001")
    }

    @Test func savedQuerySeedDecodes() throws {
        let data = Data("""
        {"github":{"_0":{"createdAt":725846400.0,"icon":"arrow.triangle.pull","id":"00000000-0000-0000-0000-000000000001","involvement":"Needs me","name":"All PRs","reminderEnabled":false,"repoPath":"","requestedTeamPaths":[],"states":["Open"],"timeUnit":"years","timeValue":25,"updatedAt":725846400.0}}}
        """.utf8)
        let query = try JSONDecoder().decode(SavedQuery.self, from: data)
        #expect(query.name == "All PRs")
        if case .github(let q) = query {
            #expect(q.involvement == .needsMe)
            #expect(q.states == [.open])
        } else {
            Issue.record("expected github query")
        }
    }

    @Test func noteSeedDecodes() throws {
        let data = Data("""
        {"id":"22222222-2222-2222-2222-222222222222","repoPath":"fixture/repo-a","covers":["src/shared*.swift"],"text":"Always guard optionals.","origin":{"handWritten":{}},"createdAt":725846400.0,"updatedAt":725846400.0,"lastUsefulAt":null,"isEnabled":true,"deletedAt":null}
        """.utf8)
        let note = try JSONDecoder().decode(ReviewNote.self, from: data)
        #expect(note.applies(toRepo: "fixture/repo-a", changedFiles: ["src/shared1.swift"]))
        #expect(!note.applies(toRepo: "fixture/repo-b", changedFiles: ["src/shared1.swift"]))
    }

    @Test func tombstoneSurvivesMerge() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var note = ReviewNote(repoPath: "fixture/repo-a", covers: [], text: "old rule")
        note.createdAt = now
        note.updatedAt = now
        var deleted = note
        deleted.deletedAt = now
        deleted.updatedAt = now.addingTimeInterval(60)
        var stale = note
        stale.deletedAt = nil
        stale.updatedAt = now.addingTimeInterval(-60)
        let result = ReviewNotesStore.merged(existing: [deleted], incoming: [stale])
        #expect(result.added == 0 && result.updated == 0)
        #expect(result.notes.first?.isDeleted == true)
    }

    @Test func presetSeedDecodes() throws {
        let data = Data("""
        {"id":"11111111-1111-1111-1111-111111111111","name":"Fixture Focused","description":"seed","isBuiltIn":false,"basePromptTemplate":"Review: {areas}.","enabledFocusAreas":["bugs","security"],"customInstructions":"be terse.","reviewStrategy":"auto","effort":"medium","agentModels":{"bugs":"fable"},"providerSinglePassModels":{},"createdAt":725846400.0,"updatedAt":725846400.0}
        """.utf8)
        let preset = try JSONDecoder().decode(ReviewPreset.self, from: data)
        #expect(preset.enabledFocusAreas == [.bugs, .security])
        #expect(preset.model(for: .bugs) == "fable")
    }

    @Test func watcherDecideGates() {
        #expect(PRWatcher.decide(headSha: "abc", review: nil, hasPack: false, reviewRunning: true) == .skip("review already running"))
        #expect(PRWatcher.decide(headSha: "abc", review: nil, hasPack: false, reviewRunning: false) == .fullReview)
    }

    @Test func involvementSets() {
        func item(_ id: String, author: String, requests: [String] = [], assignees: [String] = [], draft: Bool = false) -> WorkItem {
            var w = WorkItem(
                id: id, title: id, source: .github, author: author,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000), updatedAt: nil,
                url: URL(string: "https://github.com/fixture/repo-a/pull/\(id)")!,
                status: "open", description: nil, repoPath: "fixture/repo-a",
                branch: "x", components: [], serviceType: .github
            )
            w.reviewRequests = requests
            w.assignees = assignees
            w.isDraft = draft
            return w
        }
        let me = GitHubIdentity(login: "me", teamSlugs: [], fetchedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let items = [
            item("A", author: "me"), item("B", author: "o", requests: ["me"]),
            item("C", author: "o", assignees: ["me"]), item("D", author: "o", requests: ["x"]),
            item("E", author: "o", requests: ["me"], draft: true), item("F", author: "me", requests: ["me"]),
        ]
        let ids: ([WorkItem]) -> Set<String> = { Set($0.map(\.id)) }
        #expect(ids(QueryInvolvement.filter(items, involvement: .any, identity: me)).count == 6)
        #expect(ids(QueryInvolvement.filter(items, involvement: .needsMe, identity: me)) == ["B", "C"])
        #expect(ids(QueryInvolvement.filter(items, involvement: .mine, identity: me)) == ["A", "F"])
    }
}
