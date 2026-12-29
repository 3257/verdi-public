import Foundation

/// Store for rejected recommendations, used for AI feedback in future reviews
@MainActor
@Observable
final class FeedbackStore {
    static let shared = FeedbackStore()

    private static let defaultSubdirectory = "Verdi"
    private static let defaultFilename = "rejectedRecommendations.json"
    private static let acceptedFilename = "acceptedRecommendations.json"
    /// Envelope version shared by both feedback files
    static let schemaVersion: StorageSchema.Version = 1

    private let storage: StorageProvider
    private let automaticMirroring: Bool
    /// Where posted findings are kept; nil keeps them in memory only (tests)
    private let acceptedStorage: StorageProvider?
    private var applyingMirrorImport = false
    /// A saved file exists but could not be decoded; saving that file is refused so it is never replaced
    private(set) var rejectedReadFailed = false
    private(set) var acceptedReadFailed = false
    private var rejectedUnsaved = false
    private var acceptedUnsaved = false
    /// Changes in this session that are not on disk
    var hasUnsavedChanges: Bool { rejectedUnsaved || acceptedUnsaved }
    private(set) var rejectedRecommendations: [RejectedRecommendation] = []
    private(set) var acceptedRecommendations: [AcceptedRecommendation] = []

    var liveAcceptedRecommendations: [AcceptedRecommendation] { acceptedRecommendations.filter { $0.deletedAt == nil } }
    var liveRejectedRecommendations: [RejectedRecommendation] { rejectedRecommendations.filter { $0.deletedAt == nil } }

    /// Initialize with default Application Support storage
    convenience init() {
        let storage = fixtureAwareStorage(
            subdirectory: Self.defaultSubdirectory,
            filename: Self.defaultFilename
        )
        let accepted = fixtureAwareStorage(
            subdirectory: Self.defaultSubdirectory,
            filename: Self.acceptedFilename
        )
        self.init(storage: storage, acceptedStorage: accepted, automaticMirroring: true)
    }

    /// Initialize with custom storage providers (for testing)
    init(storage: StorageProvider, acceptedStorage: StorageProvider? = nil, automaticMirroring: Bool = false) {
        self.storage = storage
        self.acceptedStorage = acceptedStorage
        self.automaticMirroring = automaticMirroring
        load()
    }

    /// Add a rejected recommendation for AI feedback
    func addRejection(_ recommendation: PRRecommendation, reason: String? = nil, prURL: String? = nil, repoPath: String? = nil,
                      reviewId: UUID? = nil) {
        let rejection = RejectedRecommendation(recommendation: recommendation, reason: reason, prURL: prURL,
                                               repoPath: repoPath, reviewId: reviewId)
        rejectedRecommendations.append(rejection)
        save()
    }

    /// Remember a finding the user approved and posted
    func addAcceptance(_ recommendation: PRRecommendation, repoPath: String?, prURL: String? = nil) {
        addAcceptances([recommendation], repoPath: repoPath, prURL: prURL)
    }

    /// Remember a whole posted batch at once. One mutation and one write, because a per-finding
    /// loop re-renders every view observing this store and rewrites the file on each pass.
    func addAcceptances(_ recommendations: [PRRecommendation], repoPath: String?, prURL: String? = nil,
                        reviewId: UUID? = nil) {
        guard !recommendations.isEmpty else { return }
        acceptedRecommendations.append(contentsOf: recommendations.map {
            AcceptedRecommendation(recommendation: $0, repoPath: repoPath, prURL: prURL, reviewId: reviewId)
        })
        saveAccepted()
    }

    func clearAcceptances() {
        // Per-record tombstones preserve exact history across machines; cleared entries remain small.
        let deletedAt = Date()
        for index in acceptedRecommendations.indices where acceptedRecommendations[index].deletedAt == nil {
            acceptedRecommendations[index].deletedAt = deletedAt
        }
        saveAccepted()
    }

    /// Get recent rejections for prompt injection (last N)
    func recentRejections(limit: Int = 10) -> [RejectedRecommendation] {
        Array(liveRejectedRecommendations.suffix(limit))
    }

    /// Clear all rejections
    func clearAll() {
        // Tombstone each record so clearing one machine cannot erase unrelated new records elsewhere.
        let deletedAt = Date()
        for index in rejectedRecommendations.indices where rejectedRecommendations[index].deletedAt == nil {
            rejectedRecommendations[index].deletedAt = deletedAt
        }
        save()
    }

    /// Remove a specific rejection
    func removeRejection(id: UUID) {
        guard let index = rejectedRecommendations.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        rejectedRecommendations[index].deletedAt = Date()
        save()
    }

    /// Merge a feedback mirror into the authoritative local store by id and timestamp.
    func mergeImported(accepted incomingAccepted: [AcceptedRecommendation], rejected incomingRejected: [RejectedRecommendation]) -> (added: Int, updated: Int) {
        let acceptedResult = RecordEnvelope<AcceptedRecommendation>.merged(
            existing: acceptedRecommendations.map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.deletedAt ?? $0.acceptedAt, deletedAt: $0.deletedAt, record: $0) },
            incoming: incomingAccepted.map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.deletedAt ?? $0.acceptedAt, deletedAt: $0.deletedAt, record: $0) }
        )
        let rejectedResult = RecordEnvelope<RejectedRecommendation>.merged(
            existing: rejectedRecommendations.map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.deletedAt ?? $0.rejectedAt, deletedAt: $0.deletedAt, record: $0) },
            incoming: incomingRejected.map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.deletedAt ?? $0.rejectedAt, deletedAt: $0.deletedAt, record: $0) }
        )
        acceptedRecommendations = acceptedResult.records.map { entry in
            var record = entry.record
            record.deletedAt = entry.deletedAt
            return record
        }
        rejectedRecommendations = rejectedResult.records.map { entry in
            var record = entry.record
            record.deletedAt = entry.deletedAt
            return record
        }
        applyingMirrorImport = true
        defer { applyingMirrorImport = false }
        saveAccepted()
        save()
        return (acceptedResult.added + rejectedResult.added, acceptedResult.updated + rejectedResult.updated)
    }

    /// Total rejection count
    var count: Int {
        liveRejectedRecommendations.count
    }

    // MARK: - Persistence

    private func load() {
        do {
            rejectedReadFailed = false
            guard let data = try storage.load() else {
                rejectedRecommendations = []
                return
            }
            rejectedRecommendations = try StorageSchema.decode([RejectedRecommendation].self, from: data, version: Self.schemaVersion)
        } catch {
            Logger.error("FeedbackStore", "Failed to load rejected recommendations", error: error)
            storage.preserveUnreadableData()
            rejectedRecommendations = []
            rejectedReadFailed = true
        }
        do {
            acceptedReadFailed = false
            if let data = try acceptedStorage?.load() {
                acceptedRecommendations = try StorageSchema.decode([AcceptedRecommendation].self, from: data, version: Self.schemaVersion)
            }
        } catch {
            Logger.error("FeedbackStore", "Failed to load accepted recommendations", error: error)
            acceptedStorage?.preserveUnreadableData()
            acceptedRecommendations = []
            acceptedReadFailed = true
        }
    }

    // A file this version cannot read (corrupt, or written by a newer Verdi) stays untouched;
    // feedback recorded meanwhile lives in memory until a reload reads it.
    private func saveAccepted() {
        guard let acceptedStorage else { return }
        guard !acceptedReadFailed else {
            acceptedUnsaved = true
            Logger.warning("FeedbackStore", "Not saving accepted recommendations: the saved file could not be read")
            return
        }
        do {
            try acceptedStorage.save(try StorageSchema.encode(acceptedRecommendations, version: Self.schemaVersion))
            acceptedUnsaved = false
            mirrorAfterChangeIfEnabled()
        } catch {
            acceptedUnsaved = true
            Logger.error("FeedbackStore", "Failed to save accepted recommendations", error: error)
        }
    }

    private func save() {
        guard !rejectedReadFailed else {
            rejectedUnsaved = true
            Logger.warning("FeedbackStore", "Not saving rejected recommendations: the saved file could not be read")
            return
        }
        do {
            let data = try StorageSchema.encode(rejectedRecommendations, version: Self.schemaVersion)
            try storage.save(data)
            rejectedUnsaved = false
            mirrorAfterChangeIfEnabled()
        } catch {
            rejectedUnsaved = true
            Logger.error("FeedbackStore", "Failed to save rejected recommendations", error: error)
        }
    }

    /// Reload from disk
    func reload() {
        load()
    }

    private func mirrorAfterChangeIfEnabled() {
        guard automaticMirroring, ReviewNotesSyncSettings.enabled,
              ReviewNotesSyncSettings.feedbackEnabled,
              ReviewNotesSyncSettings.exportOnChange,
              !applyingMirrorImport else { return }
        AutomaticReviewExports.shared.enqueue("feedback") {
            _ = await ReviewMemorySync.export(store: self, repositories: ConfigurationStore.shared.repositories)
        }
    }
}

// MARK: - Feedback Prompt Extension

extension FeedbackStore {
    /// Feedback for the prompt: the per-repository memory (what the team acts on and ignores)
    /// followed by the most recent rejections, chosen by the same repository rule as the memory.
    /// Nil when there is no history at all.
    func feedbackPromptSection(repoPath: String?, previousRepoPaths: [String] = [],
                               outcomes: [UUID: PostedFindingOutcome] = [:]) -> String? {
        Self.promptSection(repoPath: repoPath, previousRepoPaths: previousRepoPaths, accepted: acceptedRecommendations, rejected: rejectedRecommendations,
                           outcomes: outcomes)
    }

    /// Pure prompt projection. Review startup can run this over immutable snapshots away from
    /// MainActor, so old feedback history never turns the start action into synchronous UI work.
    nonisolated static func promptSection(repoPath: String?, previousRepoPaths: [String] = [],
                                          accepted: [AcceptedRecommendation],
                                          rejected: [RejectedRecommendation],
                                          outcomes: [UUID: PostedFindingOutcome] = [:]) -> String? {
        let memory = ReviewMemory.promptSection(repoPath: repoPath, previousRepoPaths: previousRepoPaths,
                                                accepted: accepted, rejected: rejected, outcomes: outcomes)
        let scoped = ReviewMemory.scope(repoPath: repoPath, previousRepoPaths: previousRepoPaths,
                                        accepted: accepted, rejected: rejected)
        let recent = recentRejectionPromptSection(scoped.rejected)
        switch (memory, recent) {
        case (nil, nil): return nil
        case (let m?, nil): return m
        case (nil, let r?): return r
        case (let m?, let r?): return m + r
        }
    }

    /// Generate feedback section for prompt injection
    /// Returns nil if no rejections exist
    func feedbackPromptSection() -> String? {
        Self.recentRejectionPromptSection(rejectedRecommendations)
    }

    nonisolated private static func recentRejectionPromptSection(_ rejected: [RejectedRecommendation]) -> String? {
        let recent = rejected.filter { $0.deletedAt == nil }.suffix(5)
        guard !recent.isEmpty else { return nil }

        var section = "\n\n## Previously Rejected Recommendations (Avoid These Patterns)\n"
        section += "The user has previously rejected these types of recommendations. Avoid similar suggestions:\n"

        for rejection in recent {
            let rec = rejection.originalRecommendation
            section += "- **\(rec.type.rawValue)** - \"\(rec.title)\""
            if let reason = rejection.reason, !reason.isEmpty {
                section += " (Reason: \(reason))"
            }
            section += "\n"
        }

        return section
    }
}
