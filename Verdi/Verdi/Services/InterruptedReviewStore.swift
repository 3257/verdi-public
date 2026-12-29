import Foundation

/// Enough local metadata to offer resuming a provider session after Verdi exits unexpectedly.
struct InterruptedReviewRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String { sessionId }
    let sessionId: String
    let prNumber: String
    let prTitle: String
    let author: String
    let repoPath: String
    let prURL: URL
    let providerType: PRReviewProviderType
    let workingDirectory: URL
    let headSha: String?
    let createdAt: Date
    /// Investigations need the reviewed comparison; older records lack it
    var baseBranch: String?
    var mergeBaseSha: String?
    /// Agents in the interrupted run; nil in older records, which are treated as single-agent
    var agentCount: Int?

    /// One session of a multi-agent run holds that agent's findings only, never the full review
    var isMultiAgent: Bool { (agentCount ?? 1) > 1 }
}

enum InterruptedReviewStore {
    private static let fileName = "interruptedReviews.json"
    static let schemaVersion: StorageSchema.Version = 1
    private static let io = DispatchQueue(label: "com.extras.Verdi.interrupted-reviews")

    nonisolated static var fileURL: URL { fixtureAwareSupportFileURL(fileName) }

    /// The newest record whose PR has no live review. A record of a live review describes a
    /// session that is still running, not one that was interrupted.
    static func recordToOffer(from records: [InterruptedReviewRecord],
                              isRunning: (InterruptedReviewRecord) -> Bool) -> InterruptedReviewRecord? {
        records.filter { !isRunning($0) }.max { $0.createdAt < $1.createdAt }
    }

    static func load(from url: URL = fileURL) -> [InterruptedReviewRecord] {
        io.sync {
            guard let data = try? Data(contentsOf: url) else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return (try? StorageSchema.decode([InterruptedReviewRecord].self, from: data,
                                              version: schemaVersion, decoder: decoder)) ?? []
        }
    }

    static func save(_ record: InterruptedReviewRecord, to url: URL = fileURL) {
        io.sync {
            var records = loadUnlocked(from: url).filter { $0.id != record.id }
            records.append(record)
            records = Array(records.suffix(20))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? StorageSchema.encode(records, version: schemaVersion, encoder: encoder) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    static func remove(_ id: String, from url: URL = fileURL) {
        io.sync {
            let records = loadUnlocked(from: url).filter { $0.id != id }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? StorageSchema.encode(records, version: schemaVersion, encoder: encoder) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    static func removeAll(prNumber: String, repoPath: String, from url: URL = fileURL) {
        io.sync {
            let records = loadUnlocked(from: url).filter {
                $0.prNumber != prNumber || $0.repoPath != repoPath
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? StorageSchema.encode(records, version: schemaVersion, encoder: encoder) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func loadUnlocked(from url: URL) -> [InterruptedReviewRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? StorageSchema.decode([InterruptedReviewRecord].self, from: data,
                                          version: schemaVersion, decoder: decoder)) ?? []
    }
}
