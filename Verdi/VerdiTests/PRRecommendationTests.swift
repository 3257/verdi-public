import Testing
import Foundation
@testable import Verdi

/// Unit tests for PRRecommendation model and related types
@Suite("PR Recommendation Model Tests")
struct PRRecommendationTests {

    // MARK: - RecommendationSeverity Tests

    @Suite("Severity Tests")
    struct SeverityTests {

        @Test("Severity sort order is correct")
        func severitySortOrder() {
            #expect(RecommendationSeverity.critical.sortOrder < RecommendationSeverity.warning.sortOrder)
            #expect(RecommendationSeverity.warning.sortOrder < RecommendationSeverity.suggestion.sortOrder)
            #expect(RecommendationSeverity.suggestion.sortOrder < RecommendationSeverity.nitpick.sortOrder)
        }

        @Test("Severity icons are valid SF Symbol names")
        func severityIconsAreValidSymbols() {
            for severity in RecommendationSeverity.allCases {
                #expect(!severity.icon.isEmpty)
                // Icons should be non-empty strings representing SF Symbols
            }
        }

        @Test("Critical severity has highest priority")
        func criticalHasHighestPriority() {
            let sortedSeverities = RecommendationSeverity.allCases.sorted { $0.sortOrder < $1.sortOrder }
            #expect(sortedSeverities.first == .critical)
        }

        @Test("Nitpick severity has lowest priority")
        func nitpickHasLowestPriority() {
            let sortedSeverities = RecommendationSeverity.allCases.sorted { $0.sortOrder < $1.sortOrder }
            #expect(sortedSeverities.last == .nitpick)
        }

        @Test("All severities have distinct sort orders")
        func allSeveritiesHaveDistinctSortOrders() {
            let sortOrders = RecommendationSeverity.allCases.map { $0.sortOrder }
            let uniqueOrders = Set(sortOrders)
            #expect(sortOrders.count == uniqueOrders.count)
        }

        @Test("All severities have color values")
        func allSeveritiesHaveColors() {
            for severity in RecommendationSeverity.allCases {
                #expect(!severity.color.isEmpty)
            }
        }
    }

    // MARK: - RecommendationType Tests

    @Suite("Type Tests")
    struct TypeTests {

        @Test("All types have icons")
        func allTypesHaveIcons() {
            for type in RecommendationType.allCases {
                #expect(!type.icon.isEmpty)
            }
        }

        @Test("Type raw values are lowercase")
        func typeRawValuesAreLowercase() {
            for type in RecommendationType.allCases {
                #expect(type.rawValue == type.rawValue.lowercased())
            }
        }

        @Test("Bug type has ladybug icon")
        func bugTypeHasCorrectIcon() {
            #expect(RecommendationType.bug.icon == "ladybug.fill")
        }

        @Test("Security type has lock icon")
        func securityTypeHasCorrectIcon() {
            #expect(RecommendationType.security.icon == "lock.shield.fill")
        }
    }

    // MARK: - PRRecommendation Tests

    @Suite("Recommendation Tests")
    struct RecommendationTests {

        @Test("isInline returns true when file and line are set")
        func isInlineWhenFileAndLineSet() {
            let recommendation = PRRecommendation(
                file: "test.swift",
                line: 42,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.isInline == true)
        }

        @Test("isInline returns false when only file is set")
        func isInlineWhenOnlyFileSet() {
            let recommendation = PRRecommendation(
                file: "test.swift",
                line: nil,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.isInline == false)
        }

        @Test("isInline returns false when only line is set")
        func isInlineWhenOnlyLineSet() {
            let recommendation = PRRecommendation(
                file: nil,
                line: 42,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.isInline == false)
        }

        @Test("isInline returns false for general comments")
        func isInlineForGeneralComments() {
            let recommendation = PRRecommendation(
                file: nil,
                line: nil,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.isInline == false)
        }

        @Test("locationDescription includes file and line when both set")
        func locationDescriptionWithFileAndLine() {
            let recommendation = PRRecommendation(
                file: "src/test.swift",
                line: 42,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.locationDescription == "src/test.swift:42")
        }

        @Test("locationDescription includes only file when line is nil")
        func locationDescriptionWithFileOnly() {
            let recommendation = PRRecommendation(
                file: "src/test.swift",
                line: nil,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.locationDescription == "src/test.swift")
        }

        @Test("locationDescription returns General when no location")
        func locationDescriptionGeneral() {
            let recommendation = PRRecommendation(
                file: nil,
                line: nil,
                title: "Test",
                comment: "Comment"
            )
            #expect(recommendation.locationDescription == "General")
        }

        @Test("formattedComment includes title and type")
        func formattedCommentIncludesTitleAndType() {
            let recommendation = PRRecommendation(
                type: .bug,
                severity: .suggestion,
                title: "Fix the bug",
                comment: "This needs fixing"
            )
            let formatted = recommendation.formattedComment()
            #expect(formatted.contains("Fix the bug"))
            #expect(formatted.contains("bug"))
            #expect(formatted.contains("This needs fixing"))
        }

        @Test("formattedComment includes warning emoji for critical severity")
        func formattedCommentCriticalHasWarning() {
            let recommendation = PRRecommendation(
                severity: .critical,
                title: "Critical Issue",
                comment: "Fix immediately"
            )
            #expect(recommendation.formattedComment().hasPrefix("⚠️"))
        }

        @Test("formattedComment includes warning emoji for warning severity")
        func formattedCommentWarningHasWarning() {
            let recommendation = PRRecommendation(
                severity: .warning,
                title: "Warning Issue",
                comment: "Should fix"
            )
            #expect(recommendation.formattedComment().hasPrefix("⚠️"))
        }

        @Test("formattedComment does not include warning emoji for suggestion")
        func formattedCommentSuggestionNoWarning() {
            let recommendation = PRRecommendation(
                severity: .suggestion,
                title: "Suggestion",
                comment: "Consider this"
            )
            #expect(!recommendation.formattedComment().hasPrefix("⚠️"))
        }

        @Test("formattedComment does not include warning emoji for nitpick")
        func formattedCommentNitpickNoWarning() {
            let recommendation = PRRecommendation(
                severity: .nitpick,
                title: "Nitpick",
                comment: "Minor thing"
            )
            #expect(!recommendation.formattedComment().hasPrefix("⚠️"))
        }

        @Test("Default values are set correctly")
        func defaultValues() {
            let recommendation = PRRecommendation(title: "Test", comment: "Comment")
            #expect(recommendation.file == nil)
            #expect(recommendation.line == nil)
            #expect(recommendation.type == .general)
            #expect(recommendation.severity == .suggestion)
            #expect(recommendation.isApproved == false)
            #expect(recommendation.isApplied == false)
        }
    }

    // MARK: - Codable Tests

    @Suite("Codable Tests")
    struct CodableTests {

        @Test("PRRecommendation encodes and decodes")
        func recommendationEncodesDecodes() throws {
            let original = PRRecommendation(
                file: "test.swift",
                line: 42,
                type: .security,
                severity: .critical,
                title: "Security Issue",
                comment: "Fix this vulnerability",
                isApproved: true,
                isApplied: false
            )

            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(PRRecommendation.self, from: data)

            #expect(decoded.file == original.file)
            #expect(decoded.line == original.line)
            #expect(decoded.type == original.type)
            #expect(decoded.severity == original.severity)
            #expect(decoded.title == original.title)
            #expect(decoded.comment == original.comment)
            #expect(decoded.isApproved == original.isApproved)
            #expect(decoded.isApplied == original.isApplied)
        }

        @Test("PRRecommendation with nil values encodes and decodes")
        func recommendationWithNilsEncodesDecodes() throws {
            let original = PRRecommendation(
                file: nil,
                line: nil,
                title: "General Comment",
                comment: "Something to note"
            )

            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(PRRecommendation.self, from: data)

            #expect(decoded.file == nil)
            #expect(decoded.line == nil)
            #expect(decoded.title == original.title)
        }

        @Test("RecommendationSeverity encodes and decodes")
        func severityEncodesDecodes() throws {
            for severity in RecommendationSeverity.allCases {
                let data = try JSONEncoder().encode(severity)
                let decoded = try JSONDecoder().decode(RecommendationSeverity.self, from: data)
                #expect(decoded == severity)
            }
        }

        @Test("RecommendationType encodes and decodes")
        func typeEncodesDecodes() throws {
            for type in RecommendationType.allCases {
                let data = try JSONEncoder().encode(type)
                let decoded = try JSONDecoder().decode(RecommendationType.self, from: data)
                #expect(decoded == type)
            }
        }
    }

    // MARK: - Equatable/Hashable Tests

    @Suite("Equatable Tests")
    struct EquatableTests {

        @Test("Recommendations with same content have same deterministic ID")
        func sameContentHaveSameId() {
            let rec1 = PRRecommendation(title: "Test", comment: "Comment")
            let rec2 = PRRecommendation(title: "Test", comment: "Comment")
            #expect(rec1.id == rec2.id)
            #expect(rec1 == rec2)
        }

        @Test("Recommendations with different content have different IDs")
        func differentContentHaveDifferentIds() {
            let rec1 = PRRecommendation(title: "Test1", comment: "Comment1")
            let rec2 = PRRecommendation(title: "Test2", comment: "Comment2")
            #expect(rec1.id != rec2.id)
            #expect(rec1 != rec2)
        }

        @Test("Deterministic ID considers file and line")
        func deterministicIdConsidersFileAndLine() {
            let rec1 = PRRecommendation(file: "a.swift", line: 10, title: "Test", comment: "Comment")
            let rec2 = PRRecommendation(file: "b.swift", line: 10, title: "Test", comment: "Comment")
            let rec3 = PRRecommendation(file: "a.swift", line: 20, title: "Test", comment: "Comment")
            #expect(rec1.id != rec2.id) // Different file
            #expect(rec1.id != rec3.id) // Different line
        }

        @Test("Recommendations can be used in Sets")
        func canBeUsedInSets() {
            let rec1 = PRRecommendation(title: "Test", comment: "Comment")
            let rec2 = PRRecommendation(title: "Test", comment: "Comment") // Same content = same ID
            let rec3 = PRRecommendation(title: "Other", comment: "Other")

            var set = Set<PRRecommendation>()
            set.insert(rec1)
            set.insert(rec2) // Should not increase count (same deterministic ID)
            set.insert(rec3)

            #expect(set.count == 2)
        }
    }

    @Suite("Finding Deletion Handler Tests")
    @MainActor
    struct FindingDeletionTests {
        private final class MockStorage: StorageProvider, @unchecked Sendable {
            var data: Data?

            func load() throws -> Data? { data }
            func save(_ data: Data) throws { self.data = data }
        }

        @Test("Confirmed deletion records the repository and removes only the selected finding")
        func confirmedDeleteRecordsFeedbackAndRemovesOneFinding() {
            let storage = MockStorage()
            let feedbackStore = FeedbackStore(storage: storage)
            let before = PRRecommendation(title: "Keep before", comment: "First")
            let target = PRRecommendation(title: "Delete me", comment: "Target")
            let after = PRRecommendation(title: "Keep after", comment: "Last")

            let remaining = FindingDeletionHandler.delete(
                target,
                from: [before, target, after],
                reason: "Not actionable",
                target: RejectionTarget(repoPath: "owner/repository"),
                feedbackStore: feedbackStore
            )

            #expect(remaining == [before, after])
            #expect(feedbackStore.rejectedRecommendations.count == 1)
            #expect(feedbackStore.rejectedRecommendations.first?.originalRecommendation.id == target.id)
            #expect(feedbackStore.rejectedRecommendations.first?.reason == "Not actionable")
            #expect(feedbackStore.rejectedRecommendations.first?.repoPath == "owner/repository")
            #expect(storage.data != nil)
        }

        @Test("A finding that is not in the review is not recorded or removed")
        func missingFindingDoesNotRecordFeedback() {
            let feedbackStore = FeedbackStore(storage: MockStorage())
            let existing = PRRecommendation(title: "Keep", comment: "Still here")
            let missing = PRRecommendation(title: "Missing", comment: "Not in this review")

            let remaining = FindingDeletionHandler.delete(
                missing,
                from: [existing],
                reason: nil,
                target: RejectionTarget(repoPath: "owner/repository"),
                feedbackStore: feedbackStore
            )

            #expect(remaining == [existing])
            #expect(feedbackStore.rejectedRecommendations.isEmpty)
        }

        @Test("A rejection is counted on its review and carries the PR and review, once per finding")
        func rejectionCountsOnReview() throws {
            let feedbackStore = FeedbackStore(storage: MockStorage())
            let reviewStore = ReviewedPRStore(
                storage: MockStorage(),
                reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "rejected-\(UUID())"))
            let review = ReviewedPR(prNumber: "7", prTitle: "T",
                                    prURL: URL(string: "https://github.com/o/r/pull/7")!, repoPath: "o/r",
                                    author: "a", reviewedAt: Date(), reviewFilePath: "r.md", commitSha: "abc")
            reviewStore.add(review)
            let target = PRRecommendation(title: "Reject me", comment: "Target")

            let place = RejectionTarget(repoPath: "o/r", review: review, reviewStore: reviewStore)
            let remaining = FindingDeletionHandler.delete(
                target, from: [target], reason: "Wrong", target: place, feedbackStore: feedbackStore)
            FindingDeletionHandler.recordRejection(target, reason: "Again", target: place, feedbackStore: feedbackStore)

            #expect(remaining.isEmpty)
            let saved = try #require(reviewStore.review(withId: review.id))
            #expect(saved.rejectedRecommendationIds == [target.id.uuidString])
            #expect(ReviewLedgerEntry(review: saved, findingCount: 1).rejectedCount == 1)
            let record = try #require(feedbackStore.rejectedRecommendations.first)
            #expect(record.prURL == "https://github.com/o/r/pull/7")
            #expect(record.reviewId == review.id)
        }
    }

    // MARK: - Row Actions

    /// The rules that decide which controls a finding shows and where a tap on it goes.
    /// The recommendation list and the inline comments in the diff both read these, so a
    /// difference here is a difference between the two tabs.
    @Suite("Finding Row Action Tests")
    struct RowActionTests {

        @Test("A finding with a file opens in the diff when the host navigates")
        func inlineFindingOpensInDiff() {
            let finding = PRRecommendation(file: "App/Model.swift", line: 12, title: "T", comment: "C")
            #expect(finding.canOpenInDiff(hasNavigationHandler: true))
        }

        @Test("A general finding never opens in the diff")
        func generalFindingDoesNotOpen() {
            let finding = PRRecommendation(title: "T", comment: "C")
            #expect(finding.canOpenInDiff(hasNavigationHandler: true) == false)
        }

        @Test("A finding does not open when the host offers no navigation")
        func noHandlerMeansNoNavigation() {
            let finding = PRRecommendation(file: "App/Model.swift", line: 12, title: "T", comment: "C")
            #expect(finding.canOpenInDiff(hasNavigationHandler: false) == false)
        }

        @Test("A posted finding still opens in the diff")
        func postedFindingStillNavigates() {
            let finding = PRRecommendation(file: "App/Model.swift", line: 3, title: "T", comment: "C", isApplied: true)
            #expect(finding.canOpenInDiff(hasNavigationHandler: true))
        }

        @Test("An unposted comment can be edited and deleted")
        func unpostedFindingIsEditable() {
            let finding = PRRecommendation(title: "T", comment: "C")
            #expect(finding.canEditComment(hasEditHandler: true))
            #expect(finding.canBeDeleted(hasDeleteHandler: true))
        }

        @Test("A posted comment can be neither edited nor deleted")
        func postedFindingIsFrozen() {
            let finding = PRRecommendation(title: "T", comment: "C", isApplied: true)
            #expect(finding.canEditComment(hasEditHandler: true) == false)
            #expect(finding.canBeDeleted(hasDeleteHandler: true) == false)
        }

        @Test("Editing and deleting need their handlers")
        func handlersAreRequired() {
            let finding = PRRecommendation(title: "T", comment: "C")
            #expect(finding.canEditComment(hasEditHandler: false) == false)
            #expect(finding.canBeDeleted(hasDeleteHandler: false) == false)
        }

        @Test("A read-only finding offers nothing but still reads its state")
        func readOnlyFindingOffersNothing() {
            let finding = PRRecommendation(file: "App/Model.swift", line: 1, title: "T", comment: "C")
            #expect(finding.canOpenInDiff(hasNavigationHandler: false) == false)
            #expect(finding.canEditComment(hasEditHandler: false) == false)
            #expect(finding.canBeDeleted(hasDeleteHandler: false) == false)
            #expect(finding.selectionStateDescription == "Not selected")
        }

        @Test("Selection state distinguishes posted from unselected")
        func selectionStateDistinguishesPosted() {
            let unselected = PRRecommendation(title: "T", comment: "C")
            let selected = PRRecommendation(title: "T", comment: "C", isApproved: true)
            let posted = PRRecommendation(title: "T", comment: "C", isApplied: true)
            #expect(unselected.selectionStateDescription == "Not selected")
            #expect(selected.selectionStateDescription == "Selected")
            #expect(posted.selectionStateDescription == "Posted")
        }

        @Test("Posted wins over approved, because the row is no longer selectable")
        func postedWinsOverApproved() {
            let finding = PRRecommendation(title: "T", comment: "C", isApproved: true, isApplied: true)
            #expect(finding.selectionStateDescription == "Posted")
        }
    }
}
