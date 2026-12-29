import Foundation
import Observation

// MARK: - Model

/// Another open PR in the same repository that touches some of the same files
struct PROverlap: Hashable, Sendable {
    /// "#123"
    let prId: String
    let title: String
    /// Shared files, in the order they appear in this PR
    let files: [String]

    /// "#123 (3 files)"
    var shortSummary: String {
        "\(prId) (\(files.count) file\(files.count == 1 ? "" : "s"))"
    }
}

// MARK: - Computation

/// Pairwise file overlaps between the open PRs of one listing. Pure, so it is cheap and testable.
enum PROverlapComputer {
    /// Overlaps keyed by item id, only between open PRs of the same repository with known files
    static func overlaps(among items: [WorkItem]) -> [String: [PROverlap]] {
        let candidates = items.filter { isOpen($0) && !$0.changedFiles.isEmpty && $0.repoPath != nil }
        var result: [String: [PROverlap]] = [:]
        for item in candidates {
            let mine = Set(item.changedFiles)
            var found: [PROverlap] = []
            for other in candidates where other.id != item.id && other.repoPath == item.repoPath {
                let shared = item.changedFiles.filter { mine.contains($0) && other.changedFiles.contains($0) }
                if !shared.isEmpty {
                    found.append(PROverlap(prId: other.id, title: other.title, files: shared))
                }
            }
            if !found.isEmpty {
                // Most shared files first, then by PR number for a stable order
                result[item.id] = found.sorted {
                    if $0.files.count != $1.files.count { return $0.files.count > $1.files.count }
                    return $0.prId.localizedStandardCompare($1.prId) == .orderedAscending
                }
            }
        }
        return result
    }

    /// Items with their `overlaps` filled in
    static func annotate(_ items: [WorkItem]) -> [WorkItem] {
        let table = overlaps(among: items)
        return items.map { item in
            var copy = item
            copy.overlaps = table[item.id] ?? []
            return copy
        }
    }

    private static func isOpen(_ item: WorkItem) -> Bool {
        item.status?.uppercased() == "OPEN"
    }
}

// MARK: - Index

/// Overlaps from the latest listings, so a review can mention them without another fetch
@MainActor
@Observable
final class PROverlapIndex {
    static let shared = PROverlapIndex()

    private(set) var byKey: [String: [PROverlap]] = [:]

    /// Remember the overlaps of a fetched listing
    func record(_ items: [WorkItem]) {
        for item in items {
            guard let repoPath = item.repoPath else { continue }
            let number = item.id.replacing("#", with: "")
            byKey[Self.key(repoPath: repoPath, prNumber: number)] = item.overlaps
        }
    }

    func overlaps(repoPath: String, prNumber: String) -> [PROverlap] {
        byKey[Self.key(repoPath: repoPath, prNumber: prNumber)] ?? []
    }

    nonisolated static func key(repoPath: String, prNumber: String) -> String {
        "\(repoPath)#\(prNumber)"
    }
}
