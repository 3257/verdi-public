import Foundation

/// A conversation about one finding with the agent that reviewed the PR. The first question
/// starts from a copy of the reviewer's session where the provider can copy one, so the review's
/// own session stays as it was; every later question resumes the chat's session.
struct FindingChat: Codable, Equatable, Sendable, Identifiable {
    var id: UUID { recommendationId }
    let recommendationId: UUID
    var turns: [FindingChatTurn] = []
    /// The chat's own provider session, which every later question resumes
    var sessionId: String?
    var providerType: PRReviewProviderType?
    var model: String?
    /// Where the session ran: Claude finds a saved session only from the directory it ran in
    var workingDirectory: String?
    /// The first question continued from the reviewer's session rather than a fresh one
    var startedFromReviewer = false
    var updatedAt = Date()

    /// What every answered question cost, together
    var usage: ReviewUsage? {
        let all = turns.compactMap(\.usage)
        guard let first = all.first else { return nil }
        return all.dropFirst().reduce(first, +)
    }

    var answeredCount: Int { turns.filter { $0.answer != nil }.count }

    /// Sibling of the review markdown: `foo.md` → `foo.chats.json`
    static func url(forReviewFile reviewFile: URL) -> URL {
        reviewFile.deletingPathExtension().appendingPathExtension("chats.json")
    }

    /// Envelope version of `<review>.chats.json`
    static let schemaVersion: StorageSchema.Version = 1

    static func loadList(from data: Data) throws -> [FindingChat] {
        try StorageSchema.decode([FindingChat].self, from: data, version: schemaVersion,
                                 decoder: ReviewContextPack.decoder)
    }

    static func encodeList(_ list: [FindingChat]) throws -> Data {
        try StorageSchema.encode(list, version: schemaVersion, encoder: ReviewContextPack.encoder)
    }
}

/// One question and the agent's answer, with what that answer cost
struct FindingChatTurn: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    let question: String
    var answer: String?
    var error: String?
    var wasStopped = false
    var usage: ReviewUsage?
    var askedAt = Date()
    var answeredAt: Date?

    var isPending: Bool { answer == nil && error == nil && !wasStopped }
}

/// The serial read/merge/write transaction for one review's chats, so two chats saved together
/// cannot each replace the other. The newer copy of a chat wins.
actor FindingChatArchive {
    static let shared = FindingChatArchive()

    func save(_ chat: FindingChat, to url: URL) throws {
        var all: [UUID: FindingChat] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try FindingChat.loadList(from: Data(contentsOf: url))
            all = Dictionary(existing.map { ($0.recommendationId, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        if let existing = all[chat.recommendationId], existing.updatedAt > chat.updatedAt { return }
        all[chat.recommendationId] = chat
        let data = try FindingChat.encodeList(all.values.sorted { $0.updatedAt < $1.updatedAt })
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
