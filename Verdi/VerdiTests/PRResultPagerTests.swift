import Foundation
import Testing
@testable import Verdi

/// Paging merges: a later page must extend the listing without losing or repeating a row.
@Suite("PR result pager tests")
struct PRResultPagerTests {

    private func item(repo: String, number: Int) -> WorkItem {
        WorkItem(
            id: "#\(number)",
            title: "PR #\(number)",
            source: .github,
            author: "user\(number)",
            createdAt: Date(timeIntervalSince1970: 0),
            url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
            status: "open",
            description: nil,
            repoPath: repo,
            serviceType: .github
        )
    }

    @Test("A later page appends after the rows already shown")
    func appendsInOrder() {
        let existing = [item(repo: "a/r", number: 1), item(repo: "a/r", number: 2)]
        let merged = PRResultPager.merge(existing: existing, incoming: [item(repo: "a/r", number: 3)])
        #expect(merged.map(\.id) == ["#1", "#2", "#3"])
    }

    @Test("Rows already shown keep their place and are not duplicated")
    func deduplicatesOverlap() {
        // The gh CLI has no page offset and is asked for a larger bound, so the first page's
        // rows come back again inside the second page.
        let existing = [item(repo: "a/r", number: 1), item(repo: "a/r", number: 2)]
        let incoming = [item(repo: "a/r", number: 1), item(repo: "a/r", number: 3), item(repo: "a/r", number: 2)]
        let merged = PRResultPager.merge(existing: existing, incoming: incoming)
        #expect(merged.map(\.id) == ["#1", "#2", "#3"])
    }

    @Test("The same PR number in two repositories stays distinct")
    func repositoryKeepsIdentitiesApart() {
        let merged = PRResultPager.merge(existing: [item(repo: "a/r", number: 1)], incoming: [item(repo: "b/r", number: 1)])
        #expect(merged.count == 2)
    }

    @Test("Merging an empty page changes nothing")
    func emptyPageIsNoOp() {
        let existing = [item(repo: "a/r", number: 1)]
        #expect(PRResultPager.merge(existing: existing, incoming: []).map(\.id) == ["#1"])
    }
}

/// The shared list filter every tab uses: text matches title/author/number/#number, and a chosen
/// repository intersects with the text rather than replacing it.
@Suite("PR list filter composition")
struct PRListFilterCompositionTests {

    private func item(_ id: String, title: String, author: String, repo: String) -> WorkItem {
        WorkItem(
            id: id,
            title: title,
            source: .github,
            author: author,
            createdAt: Date(timeIntervalSince1970: 0),
            url: URL(string: "https://github.com/\(repo)/pull/\(id.replacingOccurrences(of: "#", with: ""))")!,
            status: "open",
            description: nil,
            repoPath: repo,
            serviceType: .github
        )
    }

    private var items: [WorkItem] {
        [
            item("#9887", title: "Add user authentication flow", author: "octocat", repo: "o/r"),
            item("#42", title: "Fix memory leak in cache layer", author: "wave-rider", repo: "o/r"),
        ]
    }

    @Test("Title, author, number and #number all match; unmatched text does not")
    func searchFields() {
        #expect(PRListFilter.workItems(items, search: "memory leak", repoPath: nil).map(\.id) == ["#42"])
        #expect(PRListFilter.workItems(items, search: "OCTOCAT", repoPath: nil).map(\.id) == ["#9887"])
        #expect(PRListFilter.workItems(items, search: "9887", repoPath: nil).map(\.id) == ["#9887"])
        #expect(PRListFilter.workItems(items, search: "#9887", repoPath: nil).map(\.id) == ["#9887"])
        #expect(PRListFilter.workItems(items, search: "ui-query-no-match-9e1a", repoPath: nil).isEmpty)
    }

    @Test("Search and repository filters intersect and clearing the repository restores all")
    func repositoryIntersectsWithSearch() {
        let acrossRepos = [
            item("#1", title: "Shared title", author: "a", repo: "acme/app"),
            item("#2", title: "Shared title", author: "a", repo: "acme/other"),
        ]
        #expect(PRListFilter.workItems(acrossRepos, search: "shared", repoPath: "acme/app").map(\.id) == ["#1"])
        #expect(PRListFilter.workItems(acrossRepos, search: "shared", repoPath: nil).count == 2)
        // A repository with no matching row yields nothing rather than ignoring the text.
        #expect(PRListFilter.workItems(acrossRepos, search: "missing", repoPath: "acme/app").isEmpty)
    }
}
