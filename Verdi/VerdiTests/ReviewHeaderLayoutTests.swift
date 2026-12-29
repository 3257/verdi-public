import Testing
@testable import Verdi

@Suite("Review header layout")
struct ReviewHeaderLayoutTests {
    @Test("Review again reviews the changes when it can, else the whole PR")
    func reviewAgainChoice() {
        #expect(ReviewAgainChoice.forClick(canReviewChanges: true) == .changes)
        #expect(ReviewAgainChoice.forClick(canReviewChanges: false) == .full)
    }

    @Test("Only the classic header keeps Open PR as a button; the others link the PR number")
    func prNumberLink() {
        #expect(!ReviewHeaderLayout.classic.linksPRNumber)
        #expect(ReviewHeaderLayout.allCases.filter(\.linksPRNumber) == [.grouped, .merged, .menu])
    }
}
