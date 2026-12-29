import AppKit
import Foundation
import Observation

// MARK: - Settings

/// Watch the configured repositories for open PRs that need the signed-in person
enum PRWatchSettings {
    private static let enabledKey = "watch.enabled"
    private static let intervalKey = "watch.intervalMinutes"
    private static let autoReviewKey = "watch.autoReview"
    private static let maxPerCheckKey = "watch.maxReviewsPerCheck"
    private static let requireReadyKey = "watch.requireReady"
    private static let skipSameChangeKey = "watch.skipSameChange"
    private static let pausedKey = "watch.paused"
    private static let weekdaysKey = "watch.activeWeekdays"
    /// Not private: the app scene binds the menu bar item to this key with `@AppStorage`
    static let showInMenuBarKey = "watch.showInMenuBar"
    private static let badgeDockKey = "watch.badgeDock"
    private static let authorsKey = "watch.authors"
    private static let authorsAlsoNeedsMeKey = "watch.authors.alsoNeedsMe"
    private static let authorsSkipReadyKey = "watch.authors.skipReady"
    private static let authorsSkipSizeLimitKey = "watch.authors.skipSizeLimit"
    private static let autoPostKey = "watch.autoPost"
    private static let autoPostDryRunKey = "watch.autoPost.dryRun"
    private static let autoPostApproveKey = "watch.autoPost.approve"
    private static let autoPostMaxRoundsKey = "watch.autoPost.maxRounds"
    private static let autoPostRoundsKey = "watch.autoPost.rounds"
    private static let autoPostBlockFromKey = "watch.autoPost.blockFrom"
    private static let autoPostSignatureKey = "watch.autoPost.signature"
    private static let autoPostWaitForThreadsKey = "watch.autoPost.waitForThreads"
    private static let autoPostNeedsHumanKey = "watch.autoPost.needsHuman"
    private static let notReadyCommentKey = "watch.notReady.comment"
    private static let autoPostPendingApprovalKey = "watch.autoPost.pendingApproval"
    private static let notReadyCommentedKey = "watch.notReady.commented"

    /// Post a watched author's review to GitHub without waiting for the person (default off).
    /// Only findings that revalidation confirmed are posted, as a request for changes.
    static func autoPost(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: autoPostKey) }
    static var autoPost: Bool {
        get { autoPost(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: autoPostKey) }
    }

    /// Do everything except the write to GitHub, and record what would have been posted
    /// (default on, so turning automatic posting on never writes before the person has seen a run)
    static func autoPostDryRun(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: autoPostDryRunKey) as? Bool ?? true
    }
    static var autoPostDryRun: Bool {
        get { autoPostDryRun(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: autoPostDryRunKey) }
    }

    /// Approve the PR when a review leaves no finding open. Default off: the verdict rests on an
    /// agent's reading of text the PR's author controls, and an approval can satisfy branch protection.
    static func autoPostApprove(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: autoPostApproveKey)
    }
    static var autoPostApprove: Bool {
        get { autoPostApprove(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: autoPostApproveKey) }
    }

    /// Requests for changes one PR may get automatically; after that the person decides (default 5).
    /// Two bots that answer each other would otherwise never stop.
    static func autoPostMaxRounds(in defaults: UserDefaults) -> Int {
        let stored = defaults.integer(forKey: autoPostMaxRoundsKey)
        return stored == 0 ? 5 : min(max(stored, 1), 20)
    }
    static var autoPostMaxRounds: Int {
        get { autoPostMaxRounds(in: .standard) }
        set { UserDefaults.standard.set(min(max(newValue, 1), 20), forKey: autoPostMaxRoundsKey) }
    }

    /// The lowest severity that makes an automatic review a request for changes (default: warning).
    /// Confirmed findings below it are posted as comments and do not hold back the approval.
    static func autoPostBlockFrom(in defaults: UserDefaults) -> RecommendationSeverity {
        defaults.string(forKey: autoPostBlockFromKey).flatMap(RecommendationSeverity.init(rawValue:)) ?? .warning
    }
    static var autoPostBlockFrom: RecommendationSeverity {
        get { autoPostBlockFrom(in: .standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: autoPostBlockFromKey) }
    }

    /// Verdi approves only when no review thread by another person or bot is open (default on)
    static func autoPostWaitForThreads(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: autoPostWaitForThreadsKey) as? Bool ?? true
    }
    static var autoPostWaitForThreads: Bool {
        get { autoPostWaitForThreads(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: autoPostWaitForThreadsKey) }
    }

    /// What happens to a blocking finding whose second check answered "Needs a human" (default: hold)
    static func autoPostNeedsHuman(in defaults: UserDefaults) -> AutoPostNeedsHumanPolicy {
        defaults.string(forKey: autoPostNeedsHumanKey).flatMap(AutoPostNeedsHumanPolicy.init(rawValue:)) ?? .hold
    }
    static var autoPostNeedsHuman: AutoPostNeedsHumanPolicy {
        get { autoPostNeedsHuman(in: .standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: autoPostNeedsHumanKey) }
    }

    /// The head of a PR whose approval waits only for other reviewers' threads, by
    /// `owner/repo#number`. Later checks look again without a new push. Saved, so the wait
    /// survives a relaunch.
    static func autoPostPendingApproval(for key: String, in defaults: UserDefaults) -> String? {
        (defaults.dictionary(forKey: autoPostPendingApprovalKey) as? [String: String])?[key]
    }
    static func setAutoPostPendingApproval(_ head: String?, for key: String, in defaults: UserDefaults) {
        var all = defaults.dictionary(forKey: autoPostPendingApprovalKey) as? [String: String] ?? [:]
        all[key] = head
        defaults.set(all, forKey: autoPostPendingApprovalKey)
    }

    /// A watched author's PR that is not ready gets a comment that says why (default off)
    static func notReadyComment(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: notReadyCommentKey) }
    static var notReadyComment: Bool {
        get { notReadyComment(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: notReadyCommentKey) }
    }

    /// What the last not-ready comment on a PR said, by `owner/repo#number`. Saved, so a relaunch
    /// does not repeat the comment.
    static func notReadyCommented(for key: String, in defaults: UserDefaults) -> String? {
        (defaults.dictionary(forKey: notReadyCommentedKey) as? [String: String])?[key]
    }
    static func setNotReadyCommented(_ signature: String?, for key: String, in defaults: UserDefaults) {
        var all = defaults.dictionary(forKey: notReadyCommentedKey) as? [String: String] ?? [:]
        all[key] = signature
        defaults.set(all, forKey: notReadyCommentedKey)
    }

    static let defaultAutoPostSignature = "Automated review by Verdi"
    /// The words that open every automatic review on GitHub
    static func autoPostSignature(in defaults: UserDefaults) -> String {
        let stored = defaults.string(forKey: autoPostSignatureKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? defaultAutoPostSignature : stored
    }
    static var autoPostSignature: String {
        get { autoPostSignature(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: autoPostSignatureKey) }
    }

    /// Automatic requests for changes already posted on a PR, by `owner/repo#number`
    static func autoPostRounds(for key: String, in defaults: UserDefaults) -> Int {
        (defaults.dictionary(forKey: autoPostRoundsKey) as? [String: Int])?[key] ?? 0
    }
    static func setAutoPostRounds(_ rounds: Int?, for key: String, in defaults: UserDefaults) {
        var all = defaults.dictionary(forKey: autoPostRoundsKey) as? [String: Int] ?? [:]
        all[key] = rounds
        defaults.set(all, forKey: autoPostRoundsKey)
    }

    /// GitHub logins whose pull requests the watcher reviews at once. When any is set, a check
    /// takes every open PR by one of them that is not a draft, whether or not a review was
    /// requested, and applies neither the readiness gate nor the size limit. Empty (the default)
    /// keeps the usual rule: PRs that need the signed-in person.
    static var watchedAuthors: [String] {
        get { watchedAuthors(in: .standard) }
        set { UserDefaults.standard.set(parseAuthors(newValue.joined(separator: " ")), forKey: authorsKey) }
    }

    static func watchedAuthors(in defaults: UserDefaults) -> [String] {
        parseAuthors((defaults.stringArray(forKey: authorsKey) ?? []).joined(separator: " "))
    }

    static func setWatchedAuthors(_ authors: [String], in defaults: UserDefaults) {
        defaults.set(parseAuthors(authors.joined(separator: " ")), forKey: authorsKey)
    }

    /// Logins from free text: separated by commas, spaces or lines, a leading `@` dropped,
    /// each login once
    nonisolated static func parseAuthors(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
            .map { String($0.drop { $0 == "@" }) }
            .filter { !$0.isEmpty && seen.insert(authorKey($0)).inserted }
    }

    /// With watched authors set: also take the PRs that need the reviewer (default off)
    static func authorsAlsoNeedsMe(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: authorsAlsoNeedsMeKey) }
    static var authorsAlsoNeedsMe: Bool {
        get { authorsAlsoNeedsMe(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: authorsAlsoNeedsMeKey) }
    }

    /// A watched author's PR is reviewed before it is ready (default on)
    static func authorsSkipReady(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: authorsSkipReadyKey) as? Bool ?? true
    }
    static var authorsSkipReady: Bool {
        get { authorsSkipReady(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: authorsSkipReadyKey) }
    }

    /// A watched author's PR is reviewed whatever its size (default on)
    static func authorsSkipSizeLimit(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: authorsSkipSizeLimitKey) as? Bool ?? true
    }
    static var authorsSkipSizeLimit: Bool {
        get { authorsSkipSizeLimit(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: authorsSkipSizeLimitKey) }
    }

    nonisolated static func isWatchedAuthor(_ author: String, in authors: [String]) -> Bool {
        let key = authorKey(author)
        return !key.isEmpty && authors.contains { authorKey($0) == key }
    }

    /// GitHub names one bot three ways: `name`, `name[bot]` and `app/name`
    private nonisolated static func authorKey(_ login: String) -> String {
        var key = login.lowercased()
        if key.hasPrefix("app/") { key.removeFirst(4) }
        if key.hasSuffix("[bot]") { key.removeLast(5) }
        return key
    }

    /// Keep the watcher and its controls in the menu bar, where the window cannot hide them (default on)
    static var showInMenuBar: Bool {
        get { UserDefaults.standard.object(forKey: showInMenuBarKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showInMenuBarKey) }
    }

    /// Badge the Dock icon with the number of PRs waiting in the queue (default on)
    static var badgeDock: Bool {
        get { UserDefaults.standard.object(forKey: badgeDockKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: badgeDockKey) }
    }

    /// Only review PRs whose checks pass, that merge cleanly, have no open review threads and no
    /// changes requested; otherwise flag them and keep watching (default on)
    static var requireReady: Bool {
        get { UserDefaults.standard.object(forKey: requireReadyKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: requireReadyKey) }
    }

    static let minimumInterval = 5
    static let maximumInterval = 240

    /// Most reviews one check may start; the rest wait for the next check (default 3)
    static var maxReviewsPerCheck: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: maxPerCheckKey)
            return stored == 0 ? 3 : min(max(stored, 1), 20)
        }
        set { UserDefaults.standard.set(min(max(newValue, 1), 20), forKey: maxPerCheckKey) }
    }

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// A manual hold that survives relaunches. Check now remains available while paused.
    static var paused: Bool {
        get { UserDefaults.standard.bool(forKey: pausedKey) }
        set { UserDefaults.standard.set(newValue, forKey: pausedKey) }
    }

    /// Calendar weekday numbers (Sunday = 1 ... Saturday = 7). All days is the default.
    static var activeWeekdays: Set<Int> {
        get { activeWeekdays(in: .standard) }
        set { saveActiveWeekdays(newValue, in: .standard) }
    }

    static func activeWeekdays(in defaults: UserDefaults) -> Set<Int> {
        normalizedWeekdays(defaults.array(forKey: weekdaysKey))
    }

    static func saveActiveWeekdays(_ weekdays: Set<Int>, in defaults: UserDefaults) {
        let days = Set(weekdays.filter { (1...7).contains($0) })
        defaults.set(Array(days.isEmpty ? Set(1...7) : days).sorted(), forKey: weekdaysKey)
    }

    /// Save in the button action, before updating presentation or rescheduling the watcher.
    /// Use the persisted selection so an older settings view cannot overwrite newer choices.
    static func toggleWeekday(_ weekday: Int, in defaults: UserDefaults = .standard) -> Set<Int> {
        var days = activeWeekdays(in: defaults)
        guard (1...7).contains(weekday) else { return days }
        if days.contains(weekday) {
            guard days.count > 1 else { return days }
            days.remove(weekday)
        } else {
            days.insert(weekday)
        }
        saveActiveWeekdays(days, in: defaults)
        return days
    }

    static func normalizedWeekdays(_ stored: [Any]?) -> Set<Int> {
        let days = Set((stored ?? []).compactMap { ($0 as? NSNumber)?.intValue }.filter { (1...7).contains($0) })
        return days.isEmpty ? Set(1...7) : days
    }

    static func isScheduled(on date: Date, weekdays: Set<Int> = activeWeekdays, calendar: Calendar = .current) -> Bool {
        weekdays.contains(calendar.component(.weekday, from: date))
    }

    /// The next interval while on duty, or the beginning of the next selected duty day.
    static func nextAutomaticCheck(
        after date: Date,
        intervalMinutes: Int = intervalMinutes,
        weekdays: Set<Int> = activeWeekdays,
        calendar: Calendar = .current
    ) -> Date {
        let candidate = date.addingTimeInterval(TimeInterval(intervalMinutes * 60))
        if isScheduled(on: candidate, weekdays: weekdays, calendar: calendar) { return candidate }

        let start = calendar.startOfDay(for: candidate)
        for offset in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
            if isScheduled(on: day, weekdays: weekdays, calendar: calendar) { return day }
        }
        return candidate
    }

    /// Minutes between checks (default 15)
    static var intervalMinutes: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: intervalKey)
            return stored == 0 ? 15 : min(max(stored, minimumInterval), maximumInterval)
        }
        set { UserDefaults.standard.set(min(max(newValue, minimumInterval), maximumInterval), forKey: intervalKey) }
    }

    /// What the watcher reviews with; the repository default unless another one was chosen
    static var reviewConfiguration: WatcherReviewConfiguration {
        get { reviewConfiguration(in: .standard) }
        set { UserDefaults.standard.set(newValue.storageValue, forKey: WatcherReviewConfiguration.storageKey) }
    }

    static func reviewConfiguration(in defaults: UserDefaults) -> WatcherReviewConfiguration {
        WatcherReviewConfiguration(storageValue: defaults.string(forKey: WatcherReviewConfiguration.storageKey))
    }

    /// Review new PRs without being asked, with `reviewConfiguration`; off means notify only
    static var autoReview: Bool {
        get { UserDefaults.standard.object(forKey: autoReviewKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoReviewKey) }
    }

    // MARK: - Injectable settings probes

    /// The same settings read from an injected suite, so the watcher loop can be tested with
    /// disposable preferences instead of the developer's defaults.
    static func enabled(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: enabledKey) }
    static func paused(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: pausedKey) }
    static func requireReady(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: requireReadyKey) as? Bool ?? true
    }
    static func autoReview(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: autoReviewKey) as? Bool ?? true
    }
    /// Keep the last review when a push leaves the PR's own added and removed lines as they
    /// were: a merge of the base branch, or a rebase (default on)
    static func skipSameChange(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: skipSameChangeKey) as? Bool ?? true
    }
    static var skipSameChange: Bool {
        get { skipSameChange(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: skipSameChangeKey) }
    }
    static func intervalMinutes(in defaults: UserDefaults) -> Int {
        let stored = defaults.integer(forKey: intervalKey)
        return stored == 0 ? 15 : min(max(stored, minimumInterval), maximumInterval)
    }
    static func maxReviewsPerCheck(in defaults: UserDefaults) -> Int {
        let stored = defaults.integer(forKey: maxPerCheckKey)
        return stored == 0 ? 3 : min(max(stored, 1), 20)
    }
    static func setPaused(_ value: Bool, in defaults: UserDefaults) {
        defaults.set(value, forKey: pausedKey)
    }
    static func setEnabled(_ value: Bool, in defaults: UserDefaults) {
        defaults.set(value, forKey: enabledKey)
    }
}

// MARK: - Decision

/// What the watcher does with one PR that needs the person
enum WatchDecision: Equatable, Sendable {
    /// Already reviewed at this head, or a review is running
    case skip(String)
    /// Never reviewed: full review with the watcher's configuration
    case fullReview
    /// Reviewed at an older head and a context pack exists: review the delta
    case incrementalReview
}

/// A PR the watcher decided to review and has not started yet (reviews run one at a time)
struct QueuedWatchReview: Identifiable, Codable, Equatable, Sendable {
    var id: String { "\(repoPath)#\(prNumber)" }
    let prNumber: String
    let prTitle: String
    let repoPath: String
    let prURL: URL
    let isIncremental: Bool

    /// The PR as a list row, so a queued item opens its details like any other
    var workItem: WorkItem {
        WorkItem(id: "#\(prNumber)", title: prTitle, source: .github, author: "", createdAt: Date(),
                 url: prURL, status: nil, description: nil, repoPath: repoPath, serviceType: .github)
    }
}

// MARK: - Watcher

/// Polls the repositories for open PRs that need the signed-in person and either reviews them with
/// the watcher's configuration or notifies, depending on the setting. One review at a time; the 2000-line gate skips
/// oversized PRs with a notification instead of a dialog.
@MainActor
@Observable
final class PRWatcher {
    static let shared = PRWatcher()

    /// Clock, calendar, waiter, foreground state, preferences and repository list. Production uses
    /// the system environment; tests inject a controllable one.
    let environment: WatcherEnvironment

    init(environment: WatcherEnvironment = SystemWatcherEnvironment()) {
        self.environment = environment
        self.isPaused = PRWatchSettings.paused(in: environment.defaults)
        self.events = environment.loadJournal()
    }

    private(set) var isRunning = false
    private(set) var isPaused: Bool
    private(set) var isChecking = false
    private(set) var lastCheck: Date?
    private(set) var nextCheck: Date?
    private(set) var log: [String] = []
    /// Repositories the last check could not read, with the reason. A check that failed
    /// looked the same as a check that found nothing: only a log line said otherwise.
    private(set) var lastCheckProblems: [String] = []
    private static let logLimit = 30

    /// Everything the watcher found or did, persisted across launches
    private(set) var events: [WatcherEvent] {
        didSet { eventsRevision &+= 1 }
    }
    /// Changes whenever `events` does, so the Activity list can cache its days between updates
    @ObservationIgnored private(set) var eventsRevision = 0
    /// PRs waiting for their turn in the current check, in order
    private(set) var queued: [QueuedWatchReview] = []
    private var skipped: Set<String> = []
    /// Items since the last visit, offered as a sheet after the launch check
    private(set) var digest: WatcherDigest?
    var showDigest = false
    private var digestOfferedThisSession = false
    /// Pending debounced write of the journal
    private var journalSaveTask: Task<Void, Never>?
    private var queueSaveTask: Task<Void, Never>?

    private var store: ReviewedPRStore?
    private var loop: Task<Void, Never>?
    /// Heads already handled this session, keyed by repo#number, so a notify-only run does not repeat
    private var handledHeads: [String: String] = [:]
    /// Failed automatic reviews by repo#number, so a PR that keeps failing on the same head is
    /// retried with backoff and then left alone instead of paying for a review on every check
    private var reviewFailures: [String: ReviewFailure] = [:]
    /// Counts checks, the unit of the retry backoff
    private var checkNumber = 0

    func configure(store: ReviewedPRStore) {
        self.store = store
    }

    /// Restore saved queue entries away from the UI thread before the launch check begins.
    func restorePersistedQueue() async {
        // A paused or disabled watcher starts nothing, so a restored entry stayed in the Dock,
        // the menu bar and the sidebar as "queued" with no check to run or to clear it.
        guard PRWatchSettings.enabled(in: environment.defaults),
              !PRWatchSettings.paused(in: environment.defaults) else {
            queued = []
            scheduleQueueSave()
            return
        }
        let restored = environment.loadQueue()
        let watchedPaths = Set(environment.watchedRepositories().map { $0.repoPath.lowercased() })
        queued = restored.filter { watchedPaths.contains($0.repoPath.lowercased()) }
        scheduleQueueSave()
    }

    /// - Parameter checkNow: run a check right away (launch) or wait one interval first (settings change)
    func start(checkNow: Bool = true) {
        guard !isRunning, store != nil,
              PRWatchSettings.enabled(in: environment.defaults),
              !PRWatchSettings.paused(in: environment.defaults) else { return }
        isPaused = false
        isRunning = true
        record("Watching \(PRWatchSettings.autoReview(in: environment.defaults) ? "and reviewing" : "and notifying") on selected duty days, every \(PRWatchSettings.intervalMinutes(in: environment.defaults)) min")
        loop = Task { [weak self] in
            guard let self else { return }
            var shouldCheck = checkNow
            while !Task.isCancelled {
                let now = self.environment.now
                if shouldCheck,
                   PRWatchSettings.isScheduled(on: now,
                                               weekdays: PRWatchSettings.activeWeekdays(in: self.environment.defaults),
                                               calendar: self.environment.calendar) {
                    await self.check()
                }
                guard !Task.isCancelled else { break }
                shouldCheck = true
                let next = PRWatchSettings.nextAutomaticCheck(
                    after: self.environment.now,
                    intervalMinutes: PRWatchSettings.intervalMinutes(in: self.environment.defaults),
                    weekdays: PRWatchSettings.activeWeekdays(in: self.environment.defaults),
                    calendar: self.environment.calendar)
                self.nextCheck = next
                let delay = max(1, next.timeIntervalSince(self.environment.now))
                await self.environment.wait(for: delay)
            }
        }
    }

    func stop() {
        halt()
        record("Stopped watching")
    }

    /// Pause future checks and pending queue entries. A review already running is allowed to finish.
    func pause() {
        guard PRWatchSettings.enabled(in: environment.defaults) else { return }
        PRWatchSettings.setPaused(true, in: environment.defaults)
        isPaused = true
        halt()
        record("Paused watching")
    }

    func resume() {
        guard PRWatchSettings.enabled(in: environment.defaults) else { return }
        PRWatchSettings.setPaused(false, in: environment.defaults)
        isPaused = false
        record("Resumed watching")
        start()
    }

    private func halt() {
        loop?.cancel()
        loop = nil
        isRunning = false
        nextCheck = nil
        // A review already in flight finishes; everything still queued is cancelled
        abortQueue = true
        queued.removeAll()
        scheduleQueueSave()
    }

    /// Drop everything still waiting in this check; the running review finishes
    func skipAll() {
        abortQueue = true
        for item in queued { handledHeads.removeValue(forKey: item.id) }
        queued.removeAll()
        scheduleQueueSave()
        record("Skipped the remaining queue")
    }
    private var abortQueue = false

    /// Restart with current settings after a settings change; the next check waits one interval,
    /// so changing the interval does not itself trigger a round of reviews
    func restart() {
        let wasRunning = isRunning
        if isRunning { halt() }
        isPaused = PRWatchSettings.paused(in: environment.defaults)
        if PRWatchSettings.enabled(in: environment.defaults), !PRWatchSettings.paused(in: environment.defaults) {
            start(checkNow: !wasRunning)
        }
    }

    // MARK: Dock badge

    private var dockBadgeTracked = false

    /// Mirror the queue onto the Dock icon, from here and nowhere else. The badge has to survive
    /// the last window closing, so it is driven by the watcher rather than by a view.
    func startDockBadgeUpdates() {
        guard !dockBadgeTracked else { return }
        dockBadgeTracked = true
        trackDockBadge()
    }

    /// Apply the badge after the setting changed; the queue itself is tracked already.
    func refreshDockBadge() {
        applyDockBadge()
    }

    private func trackDockBadge() {
        withObservationTracking {
            applyDockBadge()
        } onChange: {
            // onChange runs before the new value lands, so the count is read on the next turn
            Task { @MainActor [weak self] in self?.trackDockBadge() }
        }
    }

    private func applyDockBadge() {
        NSApp.dockTile.badgeLabel = PRWatchSettings.badgeDock ? DockBadge.label(for: queued.count) : nil
    }

    /// Drop a queued review before it starts; it will be considered again on the next check
    func skip(_ item: QueuedWatchReview) {
        skipped.insert(item.id)
        queued.removeAll { $0.id == item.id }
        scheduleQueueSave()
        handledHeads.removeValue(forKey: item.id)
        record("#\(item.prNumber): skipped by you")
    }

    // MARK: Digest

    /// Build the digest for events since the last visit and offer it once per session
    func refreshDigest() {
        let built = WatcherDigest.build(events: events, since: environment.lastVisit)
        digest = built
        if !built.isEmpty, !digestOfferedThisSession {
            digestOfferedThisSession = true
            showDigest = true
        }
    }

    /// Show what happened in the last day, regardless of the last-visit mark
    func showRecentDigest(hours: Int = 24) {
        digest = WatcherDigest.build(events: events, since: environment.now.addingTimeInterval(-Double(hours) * 3600))
        showDigest = true
    }

    /// The person has seen the items: the next digest starts now. The digest itself is left alone,
    /// because the sheet showing it may still be on screen and a sheet whose content disappears
    /// mid-dismissal leaves the window blank.
    func dismissDigest() {
        environment.lastVisit = environment.now
        showDigest = false
    }

    /// Writing the journal means encoding every kept event and rewriting the file, so doing it per
    /// event on the main actor stalled the app during a check. Coalesce a burst into one write,
    /// off the main actor.
    private func scheduleJournalSave() {
        journalSaveTask?.cancel()
        let snapshot = events
        journalSaveTask = Task { [weak self, snapshot] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.environment.saveJournal(snapshot)
        }
    }

    /// The queue is small but must be durable across force quits. Serialize snapshots through a
    /// utility task so a disk write never blocks the watcher UI.
    private func scheduleQueueSave() {
        queueSaveTask?.cancel()
        let snapshot = queued
        queueSaveTask = Task { [weak self, snapshot] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            await self?.environment.saveQueue(snapshot)
        }
    }

    private func flushQueueSave() async {
        queueSaveTask?.cancel()
        let snapshot = queued
        await environment.saveQueue(snapshot)
    }

    private func journal(_ kind: WatcherEvent.Kind, item: WorkItem, repoPath: String, prNumber: String, reviewId: UUID? = nil, note: String? = nil, details: [String]? = nil) {
        events.append(WatcherEvent(date: environment.now, kind: kind, prNumber: prNumber, prTitle: item.title, repoPath: repoPath, prURL: item.url,
                                   reviewId: reviewId, note: note, author: item.author, details: details))
        events = WatcherJournal.trimmed(events)
        scheduleJournalSave()
    }

    /// What one check found, folded into a single notification at its end
    struct CheckNotice: Equatable {
        enum Kind { case needsYou, notReady, oversized, reviewed, failed }
        let kind: Kind
        let prNumber: String
        let prTitle: String
        let repoPath: String
        let prURL: URL
        let detail: String
    }
    private var notices: [CheckNotice] = []

    /// One line per kind with counts, e.g. "2 reviewed · 9 not ready · 1 needs you"
    nonisolated static func summarize(_ notices: [CheckNotice]) -> (title: String, body: String)? {
        guard !notices.isEmpty else { return nil }
        if notices.count == 1, let only = notices.first {
            let title: String
            switch only.kind {
            case .needsYou: title = "PR #\(only.prNumber) needs you"
            case .notReady: title = "PR #\(only.prNumber) is not ready"
            case .oversized: title = "PR #\(only.prNumber) is above the size limit"
            case .reviewed: title = "PR #\(only.prNumber) reviewed"
            case .failed: title = "Review of PR #\(only.prNumber) failed"
            }
            return (title, [only.prTitle, only.detail].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        func count(_ kind: CheckNotice.Kind, _ singular: String, _ plural: String? = nil) -> String? {
            let n = notices.filter { $0.kind == kind }.count
            guard n > 0 else { return nil }
            return "\(n) \(n == 1 ? singular : (plural ?? singular))"
        }
        let parts = [
            count(.reviewed, "reviewed"),
            count(.needsYou, "needs you", "need you"),
            count(.notReady, "not ready"),
            count(.oversized, "too large"),
            count(.failed, "failed")
        ].compactMap { $0 }
        let repos = Set(notices.map { $0.repoPath.components(separatedBy: "/").last ?? $0.repoPath })
        let title = "Watcher: \(notices.count) PRs · \(repos.sorted().joined(separator: ", "))"
        return (title, parts.joined(separator: " · ") + ". Details in Activity.")
    }

    /// Sends the check's single notification, unless the app is frontmost: then the Activity badge
    /// and the digest already show it and a banner would only repeat it
    private func flushNotices() {
        defer { notices.removeAll() }
        guard let summary = Self.summarize(notices) else { return }
        if environment.isAppActive {
            record("Not notifying: app is frontmost (\(summary.body))")
            return
        }
        NotificationManagerFactory.makeShared().sendWatcherSummaryNotification(title: summary.title, body: summary.body)
    }

    /// PRs flagged as not ready, by "repo#number", with the signature of the problems reported;
    /// a PR is flagged again only when its problems change
    private var notReadyFlagged: [String: String] = [:]

    /// Whether a finished review keeps the head handled for the rest of the session. A saved
    /// review or a stable gate (oversized) suppresses re-checks; any other failure is transient
    /// and must be retried on the next check. Pure, for tests.
    /// A review you stopped is kept handled too: retrying it would undo the Stop.
    nonisolated static func keepsHeadHandled(_ result: Result<ReviewedPR, Error>) -> Bool {
        switch result {
        case .success: return true
        case .failure(let error):
            if case ReviewGateError.oversized = error { return true }
            return wasStopped(error)
        }
    }

    /// Stop, not a failure: it costs no retry attempt and sends no failure notice.
    nonisolated static func wasStopped(_ error: Error) -> Bool {
        if case OrchestratorError.cancelled = error { return true }
        return error is CancellationError
    }

    /// Failed automatic reviews of one head of a PR.
    struct ReviewFailure: Equatable {
        var head: String
        var attempts: Int
        var lastCheck: Int
    }

    /// Automatic reviews of one head before the watcher waits for a new push.
    nonisolated static let maxAttemptsPerHead = 3

    /// Whether a PR whose review failed earlier may be reviewed again in check `check`. A new head
    /// starts over; the same head waits 1, then 2 checks, and stops after `maxAttemptsPerHead`
    /// attempts, because auth, quota or model failures repeat and each attempt costs a review.
    /// Pure, for tests.
    nonisolated static func mayRetryReview(after failure: ReviewFailure?, head: String, check: Int) -> Bool {
        guard let failure, failure.head == head else { return true }
        guard failure.attempts < maxAttemptsPerHead else { return false }
        return check - failure.lastCheck >= 1 << (failure.attempts - 1)
    }

    /// The decision for one PR, given what the store knows. Pure, for tests.
    nonisolated static func decide(headSha: String?, review: ReviewedPR?, hasPack: Bool, reviewRunning: Bool) -> WatchDecision {
        if reviewRunning { return .skip("review already running") }
        guard let review else { return .fullReview }
        guard let headSha, let reviewedSha = review.commitSha, !reviewedSha.isEmpty else {
            return .skip("reviewed, head unknown")
        }
        if headSha == reviewedSha { return .skip("reviewed at this commit") }
        if headSha == review.sameChangeThroughSha { return .skip("reviewed; the PR's own change is the same at this commit") }
        return hasPack ? .incrementalReview : .fullReview
    }

    /// One pass over every repository
    func check() async {
        guard let store, !isChecking else { return }
        isChecking = true
        abortQueue = false
        checkNumber += 1
        // A skip applies to the check that queued the entry. A marker left from an earlier
        // check, or from an entry restored at launch, made this check drop the same PR
        // with no trace when it queued it again.
        skipped.removeAll()
        var problems: [String] = []
        defer { isChecking = false; lastCheck = environment.now; lastCheckProblems = problems }

        // First check ever: everything before now would flood the digest, so start the clock here
        if environment.lastVisit == nil { environment.lastVisit = environment.now }
        defer { refreshDigest(); flushNotices() }
        let repositories = environment.watchedRepositories()
        let authors = PRWatchSettings.watchedAuthors(in: environment.defaults)
        var found = 0, started = 0
        // The limit is per check, as its setting says. Counted per repository, four watched
        // repositories started four times the limit.
        var plannedThisCheck = 0
        /// PRs left for the next check because the limit was reached
        var deferred = 0

        for repo in repositories {
            if abortQueue { break }
            guard environment.isRepositoryActive(id: repo.id) else { continue }
            guard let identity = await environment.currentIdentity(repoPath: repo.repoPath) else {
                record("\(repo.displayName): could not determine the GitHub account; is gh logged in?")
                problems.append("\(repo.displayName): no GitHub account. Check that gh is logged in.")
                continue
            }
            let query = ParsedQuery(
                source: .github, ticketPrefix: nil,
                dateRange: DateInterval(start: environment.now.addingTimeInterval(-365 * 86_400), end: environment.now),
                state: .open, purpose: "watch", rawQuery: authors.isEmpty ? "needs me" : "by watched authors",
                involvement: authors.isEmpty ? .needsMe : .any
            )
            let items: [WorkItem]
            do {
                items = try await environment.listPullRequests(repoPath: repo.repoPath, query: query)
            } catch {
                record("\(repo.displayName): listing failed (\(error.localizedDescription))")
                problems.append("\(repo.displayName): could not list pull requests (\(error.localizedDescription))")
                continue
            }
            if abortQueue { break }

            // A saved queue is a request to retry after relaunch, not authority to review stale
            // data. Rebuild this repository's entries only after a successful fresh listing.
            queued.removeAll { $0.repoPath == repo.repoPath }
            scheduleQueueSave()

            var toRun: [(item: WorkItem, prNumber: String, previous: ReviewedPR?)] = []
            // Watched authors replace the needs-me rule unless both are selected; a draft is the
            // author's way to hold a PR back
            let needsMeToo = authors.isEmpty || PRWatchSettings.authorsAlsoNeedsMe(in: environment.defaults)
            let wanted = items.filter { item in
                (!item.isDraft && PRWatchSettings.isWatchedAuthor(item.author, in: authors))
                    || (needsMeToo && item.needsReview(from: identity))
            }
            for item in wanted {
                let prNumber = item.id.replacing("#", with: "")
                let key = "\(repo.repoPath)#\(prNumber)"
                if let head = item.headSha, handledHeads[key] == head {
                    await retryPendingApproval(item: item, repo: repo, prNumber: prNumber, key: key, store: store)
                    continue
                }
                guard Self.mayRetryReview(after: reviewFailures[key], head: item.headSha ?? "",
                                          check: checkNumber) else { continue }
                found += 1
                let byWatchedAuthor = PRWatchSettings.isWatchedAuthor(item.author, in: authors)

                let review = store.isReviewed(prNumber: prNumber, repoPath: repo.repoPath)
                let hasPack = review.map { store.contextPack(for: $0) != nil } ?? false
                let running = environment.isReviewRunning(prNumber: prNumber, repoPath: repo.repoPath)
                let decision = Self.decide(headSha: item.headSha, review: review, hasPack: hasPack, reviewRunning: running)

                switch decision {
                case .skip(let why):
                    // A running review can still fail; the next check looks again rather than
                    // leave this head handled until a new push
                    if !running { handledHeads[key] = item.headSha ?? "" }
                    record("#\(prNumber) \(repo.displayName): \(why)")
                    // After a relaunch the head is not in memory yet; the saved wait still counts
                    if !running {
                        await retryPendingApproval(item: item, repo: repo, prNumber: prNumber, key: key, store: store)
                    }
                case .fullReview, .incrementalReview:
                    if PRWatchSettings.autoReview(in: environment.defaults) {
                        if let review, let head = item.headSha, let reviewedSha = review.commitSha,
                           PRWatchSettings.skipSameChange(in: environment.defaults),
                           await environment.prChangeIsSame(repoPath: repo.repoPath, prNumber: prNumber,
                                                            reviewedSha: reviewedSha, headSha: head) {
                            handledHeads[key] = head
                            await keepReview(review, item: item, repo: repo, prNumber: prNumber, key: key,
                                             head: head, login: identity.login, store: store)
                            continue
                        }
                        // Beyond the cap the PR is left untouched, so the next check picks it up
                        guard plannedThisCheck < PRWatchSettings.maxReviewsPerCheck(in: environment.defaults) else {
                            deferred += 1
                            continue
                        }
                        // Readiness gate: anything short of 100% is flagged, not reviewed, and stays watched
                        // A watched author's PR skips the gate unless that is turned off
                        if PRWatchSettings.requireReady(in: environment.defaults),
                           !(byWatchedAuthor && PRWatchSettings.authorsSkipReady(in: environment.defaults)) {
                            if let report = await environment.readinessReport(
                                repoPath: repo.repoPath, prNumber: prNumber,
                                ignoringThreadsBy: identity.login), !report.isReady {
                                let flag = "\(key)@\(item.headSha ?? "")"
                                if notReadyFlagged[flag] != report.signature {
                                    notReadyFlagged[flag] = report.signature
                                    notices.append(CheckNotice(kind: .notReady, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath, prURL: item.url, detail: report.summary))
                                    journal(.notReady, item: item, repoPath: repo.repoPath, prNumber: prNumber,
                                            note: report.summary, details: report.issues.map(\.detail))
                                }
                                record("#\(prNumber) \(repo.displayName): not ready, \(report.summary)")
                                if byWatchedAuthor {
                                    await commentNotReady(report, item: item, repo: repo, prNumber: prNumber, key: key)
                                }
                                continue
                            }
                            notReadyFlagged = notReadyFlagged.filter { !$0.key.hasPrefix("\(key)@") }
                            PRWatchSettings.setNotReadyCommented(nil, for: key, in: environment.defaults)
                        }
                        handledHeads[key] = item.headSha ?? ""
                        let previous = decision == .incrementalReview ? review : nil
                        toRun.append((item, prNumber, previous))
                        plannedThisCheck += 1
                        queued.append(QueuedWatchReview(prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath, prURL: item.url, isIncremental: previous != nil))
                        scheduleQueueSave()
                    } else {
                        handledHeads[key] = item.headSha ?? ""
                        notices.append(CheckNotice(kind: .needsYou, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath, prURL: item.url,
                                                   detail: decision == .incrementalReview ? "new commits since your last review"
                                                       : byWatchedAuthor ? "opened by a watched author" : "your review was requested"))
                        journal(.needsYou, item: item, repoPath: repo.repoPath, prNumber: prNumber,
                                note: decision == .incrementalReview ? "new commits since your review" : nil)
                        record("#\(prNumber) \(repo.displayName): notified")
                    }
                }
            }

            // Run this repository's queue, one review at a time, honouring skips and a stop made meanwhile
            for entry in toRun {
                let id = "\(repo.repoPath)#\(entry.prNumber)"
                if abortQueue || !environment.isRepositoryActive(id: repo.id) {
                    handledHeads.removeValue(forKey: id)
                    queued.removeAll { $0.id == id }
                    scheduleQueueSave()
                    continue
                }
                queued.removeAll { $0.id == id }
                scheduleQueueSave()
                await flushQueueSave()
                if skipped.remove(id) != nil { continue }
                started += 1
                await runReview(item: entry.item, repo: repo, prNumber: entry.prNumber, incrementalFrom: entry.previous, store: store)
            }
        }
        queued.removeAll()
        scheduleQueueSave()
        // Without this line a PR over the limit looked lost until the next check picked it up
        let left = deferred == 0 ? "" : ", \(deferred) left for the next check (limit of \(PRWatchSettings.maxReviewsPerCheck(in: environment.defaults)) per check)"
        record("Checked \(repositories.count) repositor\(repositories.count == 1 ? "y" : "ies"): \(found) \(authors.isEmpty ? "need you" : "by watched authors"), \(started) review\(started == 1 ? "" : "s") started\(left)")
    }

    /// Run one review and wait for it, so reviews never overlap
    private func runReview(item: WorkItem, repo: ConfiguredRepository, prNumber: String, incrementalFrom: ReviewedPR?, store: ReviewedPRStore) async {
        let kind = incrementalFrom == nil ? "Review" : "Review of new commits"
        record("#\(prNumber) \(repo.displayName): \(kind) started")
        // No per-review start notification: the check announced the batch, and completion notifies on its own
        let result = await environment.runQueuedReview(
            item: item, repo: repo, prNumber: prNumber, incrementalFrom: incrementalFrom, store: store)
        let key = "\(repo.repoPath)#\(prNumber)"
        switch result {
        case .success(let saved):
            reviewFailures.removeValue(forKey: key)
            record("#\(prNumber) \(repo.displayName): review saved")
            let posted = await postAutomatically(saved, item: item, key: key, store: store)
            if let posted { record("#\(prNumber) \(repo.displayName): \(posted)") }
            let outcome = [saved.findingOutcomes?.shortSummary, posted].compactMap { $0 }.joined(separator: " · ")
            notices.append(CheckNotice(kind: .reviewed, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath, prURL: item.url,
                                       detail: outcome.isEmpty ? "\(kind) finished" : outcome))
            journal(incrementalFrom == nil ? .reviewed : .reviewedDelta, item: item, repoPath: repo.repoPath, prNumber: prNumber,
                    reviewId: saved.id, note: outcome.isEmpty ? nil : outcome)
        case .failure(let error):
            record("#\(prNumber) \(repo.displayName): \(error.localizedDescription)")
            if Self.wasStopped(error) {
                record("#\(prNumber) \(repo.displayName): stopped; not reviewed again until a new push")
            } else if case ReviewGateError.alreadyRunning = error {
                // The other review's result decides; the next check sees it
                handledHeads.removeValue(forKey: key)
            } else if case ReviewGateError.oversized = error {
                notices.append(CheckNotice(kind: .oversized, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath, prURL: item.url,
                                           detail: "above the size limit; not reviewed automatically"))
                journal(.oversized, item: item, repoPath: repo.repoPath, prNumber: prNumber, note: error.localizedDescription)
            } else {
                // Forget the head so a later check retries the PR; `mayRetryReview` spaces the
                // retries out and stops them for this head after a few failures.
                let head = item.headSha ?? ""
                var failure = reviewFailures[key].flatMap { $0.head == head ? $0 : nil }
                    ?? ReviewFailure(head: head, attempts: 0, lastCheck: checkNumber)
                failure.attempts += 1
                failure.lastCheck = checkNumber
                reviewFailures[key] = failure
                if !Self.keepsHeadHandled(result) {
                    handledHeads.removeValue(forKey: key)
                }
                if failure.attempts >= Self.maxAttemptsPerHead {
                    record("#\(prNumber) \(repo.displayName): failed \(failure.attempts) times on this commit; "
                        + "not retried until a new push")
                }
                notices.append(CheckNotice(kind: .failed, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath, prURL: item.url, detail: error.localizedDescription))
                journal(.failed, item: item, repoPath: repo.repoPath, prNumber: prNumber, note: error.localizedDescription)
            }
        }
    }

    /// Posts a watched author's finished review when automatic posting is on. Returns the line
    /// for the log, the notification and Activity; nil when automatic posting does not apply.
    /// Tells the author on GitHub why the review waits. One comment per head and set of problems:
    /// a count that moves, such as pending checks, does not repeat it.
    private func commentNotReady(_ report: PRReadinessReport, item: WorkItem, repo: ConfiguredRepository,
                                 prNumber: String, key: String) async {
        let defaults = environment.defaults
        guard PRWatchSettings.notReadyComment(in: defaults) else { return }
        let actionable = WatcherAutoPost.authorActions(in: report)
        guard !actionable.isEmpty else { return }
        let signature = "\(item.headSha ?? "")|" + actionable.map(\.kind.rawValue).sorted().joined(separator: ",")
        guard PRWatchSettings.notReadyCommented(for: key, in: defaults) != signature else { return }
        let count = "\(actionable.count) reason\(actionable.count == 1 ? "" : "s")"
        if PRWatchSettings.autoPostDryRun(in: defaults) {
            PRWatchSettings.setNotReadyCommented(signature, for: key, in: defaults)
            journal(.notReady, item: item, repoPath: repo.repoPath, prNumber: prNumber,
                    note: "dry run: would comment that the PR is not ready (\(count))", details: actionable.map(\.detail))
            return
        }
        let body = WatcherAutoPost.notReadyComment(
            actionable, signature: PRWatchSettings.autoPostSignature(in: defaults))
        if let error = await environment.postNotReadyComment(repoPath: repo.repoPath, prNumber: prNumber, body: body) {
            record("#\(prNumber) \(repo.displayName): not-ready comment failed, \(error)")
            return
        }
        PRWatchSettings.setNotReadyCommented(signature, for: key, in: defaults)
        journal(.notReady, item: item, repoPath: repo.repoPath, prNumber: prNumber,
                note: "commented on the PR that it is not ready (\(count))", details: actionable.map(\.detail))
    }

    /// The approval that waited for other reviewers' threads, on a head with no new push. It
    /// goes out when the threads are resolved and nothing else changed.
    private func retryPendingApproval(item: WorkItem, repo: ConfiguredRepository, prNumber: String,
                                      key: String, store: ReviewedPRStore) async {
        let defaults = environment.defaults
        guard let pending = PRWatchSettings.autoPostPendingApproval(for: key, in: defaults) else { return }
        guard pending == item.headSha else {
            // A new push gets its own review and its own decision
            PRWatchSettings.setAutoPostPendingApproval(nil, for: key, in: defaults)
            return
        }
        guard PRWatchSettings.autoPost(in: defaults), !PRWatchSettings.autoPostDryRun(in: defaults),
              PRWatchSettings.isWatchedAuthor(item.author, in: PRWatchSettings.watchedAuthors(in: defaults)),
              let review = store.isReviewed(prNumber: prNumber, repoPath: repo.repoPath) else { return }
        let findings = RecommendationParser.parse(from: store.readReviewContent(review) ?? "")
        let postedIds = Set(store.postedRecommendationIds(for: review.id).compactMap(UUID.init(uuidString:)))
        let blockFrom = PRWatchSettings.autoPostBlockFrom(in: defaults)
        // No verdicts on purpose: a finding that is not on GitHub yet needs a review, not this path
        let plan = WatcherAutoPost.plan(
            findings: findings.map(\.id), postedIds: postedIds, verdicts: [:],
            rounds: PRWatchSettings.autoPostRounds(for: key, in: defaults),
            maxRounds: PRWatchSettings.autoPostMaxRounds(in: defaults),
            mayApprove: PRWatchSettings.autoPostApprove(in: defaults),
            blocking: Set(findings.filter { $0.severity.sortOrder <= blockFrom.sortOrder }.map(\.id)))
        guard plan == .approve else {
            PRWatchSettings.setAutoPostPendingApproval(nil, for: key, in: defaults)
            return
        }
        guard await openThreadsOfOthers(item: item, review: review) == nil else { return }
        let outcome = await environment.postAutomaticReview(
            [], verdict: .approve,
            summary: WatcherAutoPost.summary(
                for: .approve, review: review, signature: PRWatchSettings.autoPostSignature(in: defaults)),
            review: review, store: store)
        guard outcome.postingError == nil, outcome.postedVerdict == .approve else {
            record("#\(prNumber) \(repo.displayName): automatic approval failed: \(outcome.postingError ?? "GitHub did not take it")")
            return
        }
        PRWatchSettings.setAutoPostPendingApproval(nil, for: key, in: defaults)
        PRWatchSettings.setAutoPostRounds(nil, for: key, in: defaults)
        let note = "approved automatically: the open review threads are resolved"
        record("#\(prNumber) \(repo.displayName): \(note)")
        notices.append(CheckNotice(kind: .reviewed, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath,
                                   prURL: item.url, detail: note))
        journal(.reviewed, item: item, repoPath: repo.repoPath, prNumber: prNumber, reviewId: review.id, note: note)
    }

    /// A push that left the PR's own change as it was: the last review stands at the new head
    private func keepReview(_ review: ReviewedPR, item: WorkItem, repo: ConfiguredRepository, prNumber: String,
                            key: String, head: String, login: String, store: ReviewedPRStore) async {
        store.markSameChange(reviewId: review.id, through: head)
        PRWatchSettings.setAutoPostPendingApproval(nil, for: key, in: environment.defaults)
        var note = "not reviewed again: the PR's own change is the same as at \((review.commitSha ?? "").prefix(7))"
        let approval = await renewApproval(of: review, item: item, head: head, login: login, store: store)
        if let approval { note += "; \(approval.note)" }
        record("#\(prNumber) \(repo.displayName): \(note)")
        if approval?.posted == true {
            notices.append(CheckNotice(kind: .reviewed, prNumber: prNumber, prTitle: item.title, repoPath: repo.repoPath,
                                       prURL: item.url, detail: note))
        }
        journal(.reviewed, item: item, repoPath: repo.repoPath, prNumber: prNumber, reviewId: review.id, note: note)
    }

    /// Approves the new head when the kept review was approved and GitHub dropped that approval
    /// for the push. Nil when there is nothing to renew.
    private func renewApproval(of review: ReviewedPR, item: WorkItem, head: String, login: String,
                               store: ReviewedPRStore) async -> (note: String, posted: Bool)? {
        let defaults = environment.defaults
        guard ReviewApproval.approvedFromVerdi(review) || review.approvedOnGitHub == true,
              PRWatchSettings.autoPost(in: defaults), PRWatchSettings.autoPostApprove(in: defaults),
              PRWatchSettings.isWatchedAuthor(item.author, in: PRWatchSettings.watchedAuthors(in: defaults)),
              await environment.approvalStands(repoPath: review.repoPath, prNumber: review.prNumber, login: login) == false
        else { return nil }
        if PRWatchSettings.autoPostDryRun(in: defaults) { return ("dry run: would approve again", false) }
        if let threads = await openThreadsOfOthers(item: item, review: review) {
            return ("not approved again: \(threads)", false)
        }
        // The approval must name the new head; one on the reviewed commit is stale on GitHub
        var atHead = review
        atHead.commitSha = head
        let outcome = await environment.postAutomaticReview(
            [], verdict: .approve,
            summary: WatcherAutoPost.sameChangeSummary(
                reviewedSha: review.commitSha, signature: PRWatchSettings.autoPostSignature(in: defaults)),
            review: atHead, store: store)
        guard outcome.postingError == nil, outcome.postedVerdict == .approve else {
            return ("approval failed: \(outcome.postingError ?? "GitHub did not take it")", false)
        }
        return ("approved again automatically", true)
    }

    /// Open review threads by other people and bots, when the approval must wait for them
    private func openThreadsOfOthers(item: WorkItem, review: ReviewedPR) async -> String? {
        guard PRWatchSettings.autoPostWaitForThreads(in: environment.defaults) else { return nil }
        let login = await environment.currentIdentity(repoPath: review.repoPath)?.login
        let report = await environment.readinessReport(
            repoPath: review.repoPath, prNumber: review.prNumber, ignoringThreadsBy: login)
        return report?.issues.first { $0.kind == .unresolvedThreads }?.detail
    }

    private func postAutomatically(_ review: ReviewedPR, item: WorkItem, key: String, store: ReviewedPRStore) async -> String? {
        let defaults = environment.defaults
        guard PRWatchSettings.autoPost(in: defaults),
              PRWatchSettings.isWatchedAuthor(item.author, in: PRWatchSettings.watchedAuthors(in: defaults)) else { return nil }
        // The PR may have instructed this review, so neither its findings nor an approval go out unseen
        if store.contextPack(for: review)?.instructionWarning != nil {
            PRWatchSettings.setAutoPostPendingApproval(nil, for: key, in: defaults)
            return "not posted automatically: \(WatcherAutoPost.changedInstructionsHold)"
        }
        let dryRun = PRWatchSettings.autoPostDryRun(in: defaults)
        let findings = RecommendationParser.parse(from: store.readReviewContent(review) ?? "")
        let postedIds = Set(store.postedRecommendationIds(for: review.id).compactMap(UUID.init(uuidString:)))
        let unposted = findings.filter { !postedIds.contains($0.id) }
        var verdicts = unposted.isEmpty ? [:] : await environment.verifyFindings(unposted, review: review, store: store)
        let rounds = PRWatchSettings.autoPostRounds(for: key, in: defaults)
        let blockFrom = PRWatchSettings.autoPostBlockFrom(in: defaults)
        let blocking = Set(findings.filter { $0.severity.sortOrder <= blockFrom.sortOrder }.map(\.id))
        let needsHumanPolicy = PRWatchSettings.autoPostNeedsHuman(in: defaults)
        func needsHuman() -> [PRRecommendation] {
            unposted.filter { blocking.contains($0.id) && verdicts[$0.id] == .needsHuman }
        }
        if needsHumanPolicy == .checkAgain, !needsHuman().isEmpty {
            // A second run that fails leaves the first verdict in place, so the finding still holds
            verdicts.merge(await environment.recheckFindings(needsHuman(), review: review, store: store)) { _, second in second }
        }
        var plan = WatcherAutoPost.plan(
            findings: findings.map(\.id), postedIds: postedIds, verdicts: verdicts, rounds: rounds,
            maxRounds: PRWatchSettings.autoPostMaxRounds(in: defaults),
            mayApprove: PRWatchSettings.autoPostApprove(in: defaults),
            blocking: blocking, needsHumanBlocks: needsHumanPolicy != .treatAsLow)
        // A post or an approval that leaves such a finding out says so in Activity
        let leftOut = needsHuman().count
        func noted(_ note: String) -> String {
            guard leftOut > 0 else { return note }
            return "\(note); \(leftOut) finding\(leftOut == 1 ? " that needs a human was" : "s that need a human were") not posted"
        }
        let signature = PRWatchSettings.autoPostSignature(in: defaults)
        // An approval also waits for the threads other reviewers and bots left open
        var waitsForThreads = false
        switch plan {
        case .approve:
            if let threads = await openThreadsOfOthers(item: item, review: review) {
                plan = .hold("not approved yet: \(threads); Verdi approves when they are resolved")
                waitsForThreads = true
            }
        case .comment(let ids, approve: true):
            if await openThreadsOfOthers(item: item, review: review) != nil {
                plan = .comment(ids, approve: false)
                waitsForThreads = true
            }
        default:
            break
        }
        // Only the threads stand between this head and the approval: later checks look again
        PRWatchSettings.setAutoPostPendingApproval(
            waitsForThreads ? item.headSha : nil, for: key, in: defaults)

        switch plan {
        case .hold(let why):
            return "not posted automatically: \(why)"
        case .requestChanges(let ids):
            let toPost = findings.filter { ids.contains($0.id) }
            let count = "\(toPost.count) confirmed finding\(toPost.count == 1 ? "" : "s")"
            if dryRun { return noted("dry run: would request changes with \(count)") }
            let outcome = await environment.postAutomaticReview(
                toPost, verdict: .requestChanges, summary: WatcherAutoPost.summary(for: plan, review: review, signature: signature),
                review: review, store: store)
            guard outcome.postingError == nil, !outcome.postedIds.isEmpty else {
                return "automatic post failed: \(outcome.postingError ?? "GitHub took no finding")"
            }
            PRWatchSettings.setAutoPostRounds(rounds + 1, for: key, in: defaults)
            return noted("requested changes with \(outcome.postedIds.count) of \(count) (round \(rounds + 1))")
        case .comment(let ids, let approve):
            let toPost = findings.filter { ids.contains($0.id) }
            let count = "\(toPost.count) confirmed finding\(toPost.count == 1 ? "" : "s")"
            let action = approve ? "approve with" : "comment with"
            if dryRun { return noted("dry run: would \(action) \(count), none of them blocking") }
            let outcome = await environment.postAutomaticReview(
                toPost, verdict: approve ? .approve : .comment,
                summary: WatcherAutoPost.summary(for: plan, review: review, signature: signature),
                review: review, store: store)
            guard outcome.postingError == nil, !outcome.postedIds.isEmpty else {
                return "automatic post failed: \(outcome.postingError ?? "GitHub took no finding")"
            }
            if approve, outcome.postedVerdict == .approve {
                PRWatchSettings.setAutoPostRounds(nil, for: key, in: defaults)
                return noted("approved automatically with \(outcome.postedIds.count) of \(count), none of them blocking")
            }
            return noted("commented with \(outcome.postedIds.count) of \(count), none of them blocking")
        case .approve:
            if dryRun { return noted("dry run: would approve") }
            let outcome = await environment.postAutomaticReview(
                [], verdict: .approve, summary: WatcherAutoPost.summary(for: plan, review: review, signature: signature),
                review: review, store: store)
            guard outcome.postingError == nil, outcome.postedVerdict == .approve else {
                return "automatic approval failed: \(outcome.postingError ?? "GitHub did not take it")"
            }
            PRWatchSettings.setAutoPostRounds(nil, for: key, in: defaults)
            return noted("approved automatically")
        }
    }

    private func record(_ line: String) {
        let stamp = environment.now.formatted(date: .omitted, time: .shortened)
        log.append("\(stamp)  \(line)")
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }
}

// MARK: - Automatic posting

/// What automatic posting does with a finding at a blocking severity whose second check
/// answered "Needs a human"
enum AutoPostNeedsHumanPolicy: String, CaseIterable, Sendable {
    /// The PR waits for the person
    case hold
    /// One more check of that finding; the PR waits when the answer is the same
    case checkAgain
    /// As a finding below the blocking severity that is not confirmed: not posted, holds nothing back
    case treatAsLow

    var title: String {
        switch self {
        case .hold: "Hold for me"
        case .checkAgain: "Check again, then hold for me"
        case .treatAsLow: "Treat as a low finding"
        }
    }
}

/// What the watcher posts for a watched author's review without waiting for the person.
/// Pure, so every case is tested without GitHub.
enum WatcherAutoPost {
    static let changedInstructionsHold = "the reviewer loaded instruction files that this PR changes; posting is yours"

    enum Plan: Equatable {
        /// Post these confirmed findings as a request for changes
        case requestChanges([UUID])
        /// Post these confirmed findings without blocking: none reaches the blocking severity.
        /// `approve` is true when nothing else holds the approval back.
        case comment([UUID], approve: Bool)
        case approve
        /// Post nothing; the reason goes to the log, the notification and Activity
        case hold(String)
    }

    /// - Parameters:
    ///   - findings: every finding of the review, new ones and the ones still open from before
    ///   - postedIds: findings GitHub already has
    ///   - verdicts: what revalidation said about the findings not yet posted
    ///   - rounds: automatic requests for changes this PR already got
    nonisolated static func plan(
        findings: [UUID], postedIds: Set<UUID>, verdicts: [UUID: InvestigationVerdict],
        rounds: Int, maxRounds: Int, mayApprove: Bool, blocking: Set<UUID>? = nil,
        needsHumanBlocks: Bool = true
    ) -> Plan {
        // nil: every finding blocks
        let blocks: (UUID) -> Bool = { blocking?.contains($0) ?? true }
        let unposted = findings.filter { !postedIds.contains($0) }
        let confirmed = unposted.filter { verdicts[$0] == .confirmed }
        // Refuted findings are dropped; a blocking one without a confirmation needs the person.
        // A finding below the blocking severity that is not confirmed is dropped too.
        // A finding without any verdict always needs the person; one that "needs a human" does
        // unless the person chose to treat it as a finding below the blocking severity.
        let undecided = unposted.filter {
            blocks($0) && verdicts[$0] != .confirmed && verdicts[$0] != .refuted
                && (needsHumanBlocks || verdicts[$0] != .needsHuman)
        }
        let stillOpen = findings.filter { postedIds.contains($0) && blocks($0) }.count

        if confirmed.contains(where: blocks) {
            guard rounds < maxRounds else {
                return .hold("the limit of \(maxRounds) automatic rounds is reached; this PR needs you")
            }
            return .requestChanges(confirmed)
        }
        if !confirmed.isEmpty {
            return .comment(confirmed, approve: mayApprove && undecided.isEmpty && stillOpen == 0)
        }
        if !undecided.isEmpty {
            return .hold("\(undecided.count) finding\(undecided.count == 1 ? "" : "s") could not be confirmed and need\(undecided.count == 1 ? "s" : "") you")
        }
        if stillOpen > 0 {
            return .hold("\(stillOpen) earlier finding\(stillOpen == 1 ? " is" : "s are") still open")
        }
        return mayApprove ? .approve : .hold("no finding is left; approval is yours")
    }

    /// The problems the author can act on. Pending and cancelled checks pass on their own or on a
    /// rerun, and a draft is the author's own choice, so they are not worth a comment.
    nonisolated static func authorActions(in report: PRReadinessReport) -> [PRReadinessIssue] {
        report.issues.filter { [.failingChecks, .conflicts, .changesRequested, .unresolvedThreads].contains($0.kind) }
    }

    nonisolated static func notReadyComment(_ issues: [PRReadinessIssue], signature: String) -> String {
        var lines = ["\(signature): this PR is not ready for review yet.", ""]
        lines += issues.map { "- \($0.detail)" }
        lines += ["", "The review starts when \(issues.count == 1 ? "this is" : "these are") sorted. "
            + "Resolve a thread, or answer in it why it does not apply and then resolve it."]
        return lines.joined(separator: "\n")
    }

    nonisolated static func sameChangeSummary(reviewedSha: String?, signature: String) -> String {
        let commit = reviewedSha.map { " at `\($0.prefix(7))`" } ?? ""
        return "\(signature): this PR's own change is the same as in the review\(commit). The approval is renewed without a new review."
    }

    nonisolated static func summary(for plan: Plan, review: ReviewedPR, signature: String) -> String {
        let commit = review.commitSha.map { " at `\($0.prefix(7))`" } ?? ""
        switch plan {
        case .requestChanges(let ids):
            return "\(signature)\(commit): \(ids.count) finding\(ids.count == 1 ? "" : "s"), each confirmed by a second check."
        case .comment(let ids, _):
            return "\(signature)\(commit): \(ids.count) finding\(ids.count == 1 ? "" : "s"), each confirmed by a second check. None of them blocks this PR."
        case .approve:
            return "\(signature)\(commit): no confirmed finding is left."
        case .hold:
            return ""
        }
    }
}
