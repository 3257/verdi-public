import Testing
import Foundation
@testable import Verdi

/// Unit tests for PRWatcher orchestration logic
@Suite("PR Watcher Orchestration Tests")
struct PRWatcherOrchestrationTests {

    // MARK: - Pure Logic Tests (nonisolated static methods)

    @Test("decide returns fullReview for never-reviewed PR")
    func decideNeverReviewed() {
        let decision = PRWatcher.decide(headSha: "abc123", review: nil, hasPack: false, reviewRunning: false)
        #expect(decision == .fullReview)
    }

    @Test("decide returns skip when review running")
    func decideReviewRunning() {
        let review = ReviewedPR(
            prNumber: "123", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/123")!,
            repoPath: "o/r", author: "user", reviewedAt: Date(), reviewFilePath: "test.md",
            commitSha: "abc123", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        )
        let decision = PRWatcher.decide(headSha: "abc123", review: review, hasPack: true, reviewRunning: true)
        #expect(decision == .skip("review already running"))
    }

    @Test("decide returns skip when reviewed at same commit")
    func decideReviewedSameCommit() {
        let review = ReviewedPR(
            prNumber: "123", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/123")!,
            repoPath: "o/r", author: "user", reviewedAt: Date(), reviewFilePath: "test.md",
            commitSha: "abc123", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        )
        let decision = PRWatcher.decide(headSha: "abc123", review: review, hasPack: true, reviewRunning: false)
        #expect(decision == .skip("reviewed at this commit"))
    }

    @Test("decide returns incrementalReview when head changed and pack exists")
    func decideIncremental() {
        let review = ReviewedPR(
            prNumber: "123", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/123")!,
            repoPath: "o/r", author: "user", reviewedAt: Date(), reviewFilePath: "test.md",
            commitSha: "oldsha", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        )
        let decision = PRWatcher.decide(headSha: "newsha", review: review, hasPack: true, reviewRunning: false)
        #expect(decision == .incrementalReview)
    }

    @Test("decide returns fullReview when head changed but no pack")
    func decideFullReviewNoPack() {
        let review = ReviewedPR(
            prNumber: "123", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/123")!,
            repoPath: "o/r", author: "user", reviewedAt: Date(), reviewFilePath: "test.md",
            commitSha: "oldsha", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        )
        let decision = PRWatcher.decide(headSha: "newsha", review: review, hasPack: false, reviewRunning: false)
        #expect(decision == .fullReview)
    }

    @Test("decide returns skip when head unknown")
    func decideHeadUnknown() {
        let review = ReviewedPR(
            prNumber: "123", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/123")!,
            repoPath: "o/r", author: "user", reviewedAt: Date(), reviewFilePath: "test.md",
            commitSha: "oldsha", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        )
        let decision = PRWatcher.decide(headSha: nil, review: review, hasPack: true, reviewRunning: false)
        #expect(decision == .skip("reviewed, head unknown"))
    }

    @Test("keepsHeadHandled returns true for success")
    func keepsHeadHandledSuccess() {
        let result: Result<ReviewedPR, Error> = .success(ReviewedPR(
            prNumber: "123", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/123")!,
            repoPath: "o/r", author: "user", reviewedAt: Date(), reviewFilePath: "test.md",
            commitSha: "abc123", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        ))
        #expect(PRWatcher.keepsHeadHandled(result) == true)
    }

    @Test("keepsHeadHandled returns true for oversized gate error")
    func keepsHeadHandledOversized() {
        let result: Result<ReviewedPR, Error> = .failure(ReviewGateError.oversized(lines: 5000, limit: 2000))
        #expect(PRWatcher.keepsHeadHandled(result) == true)
    }

    @Test("keepsHeadHandled keeps a stopped review handled, so Stop is not undone")
    func keepsHeadHandledStopped() {
        #expect(PRWatcher.keepsHeadHandled(.failure(OrchestratorError.cancelled)) == true)
        #expect(PRWatcher.keepsHeadHandled(.failure(CancellationError())) == true)
    }

    @Test("keepsHeadHandled returns false for transient failure")
    func keepsHeadHandledTransient() {
        let result: Result<ReviewedPR, Error> = .failure(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "network error"]))
        #expect(PRWatcher.keepsHeadHandled(result) == false)
    }

    @Test("A failing head is retried with backoff, then left alone until a new push")
    func reviewRetryBackoff() {
        typealias Failure = PRWatcher.ReviewFailure
        #expect(PRWatcher.mayRetryReview(after: nil, head: "a", check: 1))

        let once = Failure(head: "a", attempts: 1, lastCheck: 10)
        #expect(PRWatcher.mayRetryReview(after: once, head: "a", check: 11), "first retry on the next check")

        let twice = Failure(head: "a", attempts: 2, lastCheck: 11)
        #expect(!PRWatcher.mayRetryReview(after: twice, head: "a", check: 12), "second retry waits one check")
        #expect(PRWatcher.mayRetryReview(after: twice, head: "a", check: 13))

        let exhausted = Failure(head: "a", attempts: PRWatcher.maxAttemptsPerHead, lastCheck: 13)
        #expect(!PRWatcher.mayRetryReview(after: exhausted, head: "a", check: 14))
        #expect(!PRWatcher.mayRetryReview(after: exhausted, head: "a", check: 1_000))
        #expect(PRWatcher.mayRetryReview(after: exhausted, head: "b", check: 14), "a new push starts over")
    }

    @Test("maxReviewsPerCheck clamps to valid range")
    func maxReviewsPerCheckClamps() {
        let original = PRWatchSettings.maxReviewsPerCheck
        defer { PRWatchSettings.maxReviewsPerCheck = original }
        // Default is 3
        #expect(PRWatchSettings.maxReviewsPerCheck >= 1)
        #expect(PRWatchSettings.maxReviewsPerCheck <= 20)
        
        // Test setter clamps
        PRWatchSettings.maxReviewsPerCheck = 0
        #expect(PRWatchSettings.maxReviewsPerCheck == 1)
        
        PRWatchSettings.maxReviewsPerCheck = 50
        #expect(PRWatchSettings.maxReviewsPerCheck == 20)
        
        PRWatchSettings.maxReviewsPerCheck = 5
        #expect(PRWatchSettings.maxReviewsPerCheck == 5)
    }

    @Test("intervalMinutes clamps to valid range")
    func intervalMinutesClamps() {
        let original = PRWatchSettings.intervalMinutes
        defer { PRWatchSettings.intervalMinutes = original }
        // Default is 15
        #expect(PRWatchSettings.intervalMinutes >= PRWatchSettings.minimumInterval)
        #expect(PRWatchSettings.intervalMinutes <= PRWatchSettings.maximumInterval)
        
        // Test setter clamps
        PRWatchSettings.intervalMinutes = 0
        #expect(PRWatchSettings.intervalMinutes == PRWatchSettings.minimumInterval)
        
        PRWatchSettings.intervalMinutes = 500
        #expect(PRWatchSettings.intervalMinutes == PRWatchSettings.maximumInterval)
        
        PRWatchSettings.intervalMinutes = 30
        #expect(PRWatchSettings.intervalMinutes == 30)
    }

    @Test("activeWeekdays handles empty and full sets")
    func activeWeekdays() {
        #expect(PRWatchSettings.normalizedWeekdays(nil) == Set(1...7))
        #expect(PRWatchSettings.normalizedWeekdays([]) == Set(1...7))
        #expect(PRWatchSettings.normalizedWeekdays([1, 3, 5]) == Set([1, 3, 5]))
        #expect(PRWatchSettings.normalizedWeekdays([0, 8, "invalid", 2]) == [2])
    }

    @Test("Friday-only duty survives reopening preferences after each click")
    func fridayDutyPersists() throws {
        let suite = "test.watcher.duty.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PRWatchSettings.activeWeekdays(in: defaults) == Set(1...7))

        var expected = Set(1...7)
        for day in [2, 3, 4, 5, 7, 1] {
            expected.remove(day)
            #expect(PRWatchSettings.toggleWeekday(day, in: defaults) == expected)
            let reopened = try #require(UserDefaults(suiteName: suite))
            #expect(PRWatchSettings.activeWeekdays(in: reopened) == expected)
        }
        #expect(PRWatchSettings.activeWeekdays(in: defaults) == [6])
        // Reading startup settings must not replace a saved choice with the default.
        for _ in 0..<10 {
            #expect(PRWatchSettings.activeWeekdays(in: defaults) == [6])
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let sunday = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 4)))
        #expect(!PRWatchSettings.isScheduled(on: sunday, weekdays: PRWatchSettings.activeWeekdays(in: defaults), calendar: calendar))
    }

    @Test("Duty selection retains its last day and uses the latest persisted choice")
    func dutySelectionProtectsSavedChoice() throws {
        let suite = "test.watcher.duty.latest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        PRWatchSettings.saveActiveWeekdays([6], in: defaults)
        #expect(PRWatchSettings.toggleWeekday(6, in: defaults) == [6])
        #expect(PRWatchSettings.toggleWeekday(8, in: defaults) == [6])
        PRWatchSettings.saveActiveWeekdays([2, 6], in: defaults)
        #expect(PRWatchSettings.toggleWeekday(2, in: defaults) == [6])
        #expect(PRWatchSettings.activeWeekdays(in: defaults) == [6])
        #expect(PRWatchSettings.toggleWeekday(7, in: defaults) == [6, 7])
    }

    @Test("isScheduled respects active weekdays")
    func isScheduled() {
        let calendar = Calendar.current
        let sunday = calendar.date(from: DateComponents(year: 2024, month: 1, day: 7))! // Sunday
        let monday = calendar.date(from: DateComponents(year: 2024, month: 1, day: 8))! // Monday
        
        #expect(PRWatchSettings.isScheduled(on: sunday, weekdays: [1]) == true)
        #expect(PRWatchSettings.isScheduled(on: monday, weekdays: [1]) == false)
        
        #expect(PRWatchSettings.isScheduled(on: sunday, weekdays: [2]) == false)
        #expect(PRWatchSettings.isScheduled(on: monday, weekdays: [2]) == true)
        
    }

    @Test("nextAutomaticCheck skips off days")
    func nextAutomaticCheckSkipsOffDays() {
        let calendar = Calendar.current
        let friday = calendar.date(from: DateComponents(year: 2024, month: 1, day: 5))! // Friday
        
        
        let next = PRWatchSettings.nextAutomaticCheck(after: friday, intervalMinutes: 60, weekdays: [1, 7])
        // Should skip to Saturday
        let nextWeekday = calendar.component(.weekday, from: next)
        #expect(nextWeekday == 7) // Saturday
        
    }

    @Test("nextAutomaticCheck respects the injected timezone")
    func nextAutomaticCheckRespectsTimezone() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var plusTen = Calendar(identifier: .gregorian)
        plusTen.timeZone = try #require(TimeZone(secondsFromGMT: 10 * 3600))
        // 2024-01-08 20:00 UTC is Monday evening in UTC but Tuesday morning in +10.
        let instant = try #require(utc.date(from: DateComponents(year: 2024, month: 1, day: 8, hour: 20)))

        let inUTC = PRWatchSettings.nextAutomaticCheck(after: instant, intervalMinutes: 60, weekdays: [3], calendar: utc)
        let inPlusTen = PRWatchSettings.nextAutomaticCheck(after: instant, intervalMinutes: 60, weekdays: [3], calendar: plusTen)

        #expect(utc.component(.weekday, from: inUTC) == 3)
        #expect(plusTen.component(.weekday, from: inPlusTen) == 3)
        #expect(inUTC != inPlusTen, "the same instant lands on a different duty day per timezone")
    }

    @Test("nextAutomaticCheck crosses midnight into the next duty day")
    func nextAutomaticCheckAcrossMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let lateMonday = try #require(calendar.date(from: DateComponents(year: 2024, month: 1, day: 8, hour: 23, minute: 30)))

        let next = PRWatchSettings.nextAutomaticCheck(after: lateMonday, intervalMinutes: 60, weekdays: [3], calendar: calendar)

        #expect(calendar.component(.weekday, from: next) == 3)
        #expect(next > lateMonday)
    }
}
