import Foundation
import Testing
@testable import Verdi

/// The repository filter menu is built from whatever is on screen, so it can hold two entries
/// for one repository when it has changed owner: reviews from before the move carry the old path.
@Suite("PR List Filter Menu Tests")
struct PRListFilterMenuTests {

    private static let movedRepo = [
        "sample-owner/other-repo",
        "example-org/sample-ios",
        "example-org-next/sample-ios",
    ]

    @Test("A name only one repository uses shows as that name")
    func uniqueNameStaysShort() {
        #expect(PRListFilter.menuLabel(for: "sample-owner/other-repo", among: Self.movedRepo) == "other-repo")
    }

    @Test("A name two owners share shows the owner as well")
    func sharedNameIsQualified() {
        // Otherwise the menu holds two identical rows and picking one is a guess.
        #expect(PRListFilter.menuLabel(for: "example-org/sample-ios", among: Self.movedRepo) == "example-org/sample-ios")
        #expect(PRListFilter.menuLabel(for: "example-org-next/sample-ios", among: Self.movedRepo) == "example-org-next/sample-ios")
    }

    @Test("Every entry is distinct, which is the point")
    func everyEntryIsDistinct() {
        let labels = Self.movedRepo.map { PRListFilter.menuLabel(for: $0, among: Self.movedRepo) }
        #expect(Set(labels).count == labels.count)
    }

    @Test("Names are compared without case, as GitHub treats them")
    func caseDoesNotHideTheClash() {
        let paths = ["acme/App", "other/app"]
        #expect(PRListFilter.menuLabel(for: "acme/App", among: paths) == "acme/App")
    }

    @Test("A single repository is never qualified")
    func aLoneRepositoryStaysShort() {
        #expect(PRListFilter.menuLabel(for: "acme/app", among: ["acme/app"]) == "app")
    }

    @Test("A path with no owner falls back to itself")
    func pathWithoutAnOwner() {
        #expect(PRListFilter.repositoryName(of: "app") == "app")
        #expect(PRListFilter.repositoryName(of: "acme/") == "acme/")
    }

    @Test("Filtering still matches on the full path, not the label")
    func filteringUsesThePath() {
        // The two entries must select different sets, which is what the label change protects.
        #expect(PRListFilter.matches(search: "", repoPath: "example-org-next/sample-ios", itemRepoPath: "example-org-next/sample-ios", fields: []))
        #expect(PRListFilter.matches(search: "", repoPath: "example-org-next/sample-ios", itemRepoPath: "example-org/sample-ios", fields: []) == false)
    }
}

// MARK: - Row Review Lookup

@Suite("PR row review lookup")
@MainActor
struct WorkItemReviewLookupTests {
    @Test("Row review state comes from one pass over the list")
    func workItemReviewLookup() {
        let url7 = URL(string: "https://github.com/o/r/pull/7")!
        let url8 = URL(string: "https://github.com/o/r/pull/8")!
        var item = WorkItem(id: "#7", title: "Change", source: .github, author: "author", createdAt: FixedClock.now,
                            url: url7, status: "Open", description: nil, repoPath: "o/r")
        item.assignees = ["me"]
        let other = WorkItem(id: "#8", title: "Other", source: .github, author: "author", createdAt: FixedClock.now,
                             url: url8, status: "Open", description: nil, repoPath: "o/r")
        let newest = ReviewedPR(prNumber: "7", prTitle: "Change", prURL: url7, repoPath: "o/r", author: "author",
                                reviewedAt: FixedClock.now, reviewFilePath: "new.md")
        let older = ReviewedPR(prNumber: "7", prTitle: "Change", prURL: url7, repoPath: "o/r", author: "author",
                               reviewedAt: FixedClock.now.addingTimeInterval(-60), reviewFilePath: "old.md")
        var identityCalls = 0
        let lookup = WorkItemReviewLookup(
            items: [item, other],
            reviewedPRs: [newest, older],
            reviewActivity: ["8-o/r": ReviewedPRStore.ReviewActivity()],
            identity: { _ in
                identityCalls += 1
                return GitHubIdentity(login: "me", teamSlugs: [], fetchedAt: FixedClock.now)
            }
        )

        #expect(lookup.status(for: item).reviewedPR?.id == newest.id)
        #expect(lookup.status(for: item).needsMe)
        #expect(!lookup.status(for: item).isReviewInProgress)
        #expect(lookup.status(for: other).isReviewInProgress)
        #expect(!lookup.status(for: other).needsMe)
        #expect(identityCalls == 1, "The identity is read once per repository")
    }
}
