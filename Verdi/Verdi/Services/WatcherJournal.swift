import Foundation

// MARK: - Event

/// One thing the watcher did or found, kept so the next visit can be summarised
struct WatcherEvent: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A PR started needing the person (notify-only mode, or before a review begins)
        case needsYou
        /// A full review finished
        case reviewed
        /// Only the new commits were reviewed
        case reviewedDelta
        /// Above the size limit, not reviewed
        case oversized
        /// The review failed
        case failed
        /// Not reviewed: checks failing, conflicts, open review threads or changes requested
        case notReady
    }

    var id = UUID()
    let date: Date
    let kind: Kind
    let prNumber: String
    let prTitle: String
    let repoPath: String
    let prURL: URL
    /// The saved review, for reviewed kinds
    var reviewId: UUID?
    var note: String?
    /// PR author, for the note to the owner
    var author: String?
    /// Readiness problems, one per line, for notReady events
    var details: [String]?

    /// The PR as a list row, so the journal can open it in the detail column like any other list.
    /// The detail view fetches the rest from GitHub by number and repository.
    var workItem: WorkItem {
        WorkItem(
            id: "#\(prNumber)",
            title: prTitle,
            source: .github,
            author: author ?? "",
            createdAt: date,
            url: prURL,
            status: nil,
            description: nil,
            repoPath: repoPath,
            serviceType: .github
        )
    }

    /// Message the person can send to the PR author about why the review is on hold
    var ownerMessage: String? {
        guard kind == .notReady, let details, !details.isEmpty else { return nil }
        return PRReadinessReport.ownerMessage(prNumber: prNumber, prTitle: prTitle, author: author, prURL: prURL, issues: details)
    }
}

// MARK: - Journal

/// Append-only file of watcher events, capped, plus the "last visit" mark
enum WatcherJournal {
    static let capacity = 300
    private static let lastVisitKey = "watch.lastVisit"
    private static let fileName = "watcherEvents.json"
    /// Envelope version of watcherEvents.json
    static let schemaVersion: StorageSchema.Version = 1

    nonisolated static var fileURL: URL { fixtureAwareSupportFileURL(fileName) }

    /// When the person last dismissed the digest (or the app first ran the watcher)
    static var lastVisit: Date? {
        get { UserDefaults.standard.object(forKey: lastVisitKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastVisitKey) }
    }

    static func load(from url: URL = fileURL) -> [WatcherEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try StorageSchema.decode([WatcherEvent].self, from: data, version: schemaVersion, decoder: decoder)
        } catch {
            Logger.error("WatcherJournal", "Failed to load the watcher journal", error: error)
            // The next save starts a new journal, so keep the old one beside it first
            ApplicationSupportStorage.preserveUnreadableFile(at: url)
            return []
        }
    }

    static func save(_ events: [WatcherEvent], to url: URL = fileURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? StorageSchema.encode(trimmed(events), version: schemaVersion, encoder: encoder) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Newest `capacity` events
    static func trimmed(_ events: [WatcherEvent]) -> [WatcherEvent] {
        events.count > capacity ? Array(events.suffix(capacity)) : events
    }
}

/// The watcher queue is a recoverable request list: each entry is revalidated with GitHub before
/// it runs after launch, so persisting it never makes a stale head eligible for automatic review.
enum WatcherQueueStore {
    private static let fileName = "watcherQueue.json"
    static let schemaVersion: StorageSchema.Version = 1
    private static let io = DispatchQueue(label: "com.extras.Verdi.watcher-queue")

    nonisolated static var fileURL: URL { fixtureAwareSupportFileURL(fileName) }

    static func load(from url: URL = fileURL) -> [QueuedWatchReview] {
        io.sync { loadUnlocked(from: url) }
    }

    static func save(_ queue: [QueuedWatchReview], to url: URL = fileURL) {
        io.sync {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? StorageSchema.encode(queue, version: schemaVersion, encoder: encoder) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func loadUnlocked(from url: URL) -> [QueuedWatchReview] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? StorageSchema.decode([QueuedWatchReview].self, from: data, version: schemaVersion)) ?? []
    }
}

// MARK: - Digest

/// What happened since the last visit, grouped for the sheet
struct WatcherDigest: Equatable, Sendable {
    let since: Date?
    var reviewed: [WatcherEvent] = []
    var needsYou: [WatcherEvent] = []
    var skipped: [WatcherEvent] = []
    var failed: [WatcherEvent] = []
    var notReady: [WatcherEvent] = []

    var isEmpty: Bool { reviewed.isEmpty && needsYou.isEmpty && skipped.isEmpty && failed.isEmpty && notReady.isEmpty }
    var count: Int { reviewed.count + needsYou.count + skipped.count + failed.count + notReady.count }

    /// Events after `since` (all when nil), newest first, one entry per PR per group so a PR that was
    /// noticed and then reviewed shows only as reviewed
    static func build(events: [WatcherEvent], since: Date?) -> WatcherDigest {
        var digest = WatcherDigest(since: since)
        let recent = events
            .filter { event in
                guard let since else { return true }
                return event.date > since
            }
            .sorted { $0.date > $1.date }
        var reviewedKeys = Set<String>()
        var seen = Set<String>()
        func key(_ e: WatcherEvent) -> String { "\(e.repoPath)#\(e.prNumber)" }

        for event in recent where event.kind == .reviewed || event.kind == .reviewedDelta {
            guard reviewedKeys.insert(key(event)).inserted else { continue }
            digest.reviewed.append(event)
        }
        for event in recent {
            let k = key(event)
            switch event.kind {
            case .reviewed, .reviewedDelta:
                continue
            case .needsYou:
                // A PR that was reviewed since does not also need attention here
                guard !reviewedKeys.contains(k), seen.insert("need-\(k)").inserted else { continue }
                digest.needsYou.append(event)
            case .oversized:
                guard seen.insert("skip-\(k)").inserted else { continue }
                digest.skipped.append(event)
            case .failed:
                guard !reviewedKeys.contains(k), seen.insert("fail-\(k)").inserted else { continue }
                digest.failed.append(event)
            case .notReady:
                // Reviewed since means it became ready; only the latest not-ready state per PR
                guard !reviewedKeys.contains(k), seen.insert("notready-\(k)").inserted else { continue }
                digest.notReady.append(event)
            }
        }
        return digest
    }
}
