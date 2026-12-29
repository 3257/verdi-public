import Foundation

enum RecordEnvelopeKind: String, Sendable {
    case feedback
    case reviews
    case verifications
}

/// A versioned, repository-scoped record file used by git-backed record mirrors.
/// The envelope stays independent of views and store actors so sync code can merge snapshots.
struct RecordEnvelope<Record: Codable & Identifiable & Sendable>: Codable, Sendable where Record.ID == UUID {
    struct Entry: Codable, Sendable {
        let id: UUID
        let timestamp: Date
        let deletedAt: Date?
        let record: Record

        init(id: UUID, timestamp: Date, deletedAt: Date? = nil, record: Record) {
            self.id = id
            self.timestamp = timestamp
            self.deletedAt = deletedAt
            self.record = record
        }
    }

    static var currentSchemaVersion: Int { 1 }

    /// Produce a safe filename inside a mirror directory from GitHub's `owner/repository` path.
    static func filename(repoPath: String, kind: RecordEnvelopeKind) -> String? {
        let components = repoPath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2,
              components.allSatisfy({ $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_.-")).contains($0) }) })
        else { return nil }
        return "\(components[0])__\(components[1]).\(kind.rawValue).json"
    }

    let schemaVersion: Int
    let repoPath: String
    let writtenAt: Date
    let records: [Entry]

    init(repoPath: String, records: [Entry], writtenAt: Date = Date(), schemaVersion: Int = currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.repoPath = repoPath
        self.writtenAt = writtenAt
        self.records = records
    }

    /// Merge by stable id. The newer timestamp wins; on ties keep the existing copy.
    /// Tombstones are ordinary entries and therefore participate in the same ordering.
    nonisolated static func merged(existing: [Entry], incoming: [Entry]) -> (records: [Entry], added: Int, updated: Int) {
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var added = 0
        var updated = 0
        for entry in incoming {
            if let current = byID[entry.id] {
                if entry.timestamp > current.timestamp {
                    byID[entry.id] = entry
                    updated += 1
                }
            } else {
                byID[entry.id] = entry
                added += 1
            }
        }
        return (byID.values.sorted { $0.timestamp < $1.timestamp }, added, updated)
    }
}
