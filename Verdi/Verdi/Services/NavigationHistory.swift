import Foundation
import Observation

/// What the detail column shows. Kept apart from `SidebarSelection` on purpose: the list in the
/// middle and the thing open on the right change independently, so opening a review from the
/// watcher's journal no longer takes the journal away.
enum DetailRoute: Hashable {
    case review(ReviewedPR)
    case pullRequest(WorkItem)
    case reviewProgress(prNumber: String, repoPath: String)
}

extension DetailRoute {
    /// Identity that survives a value changing underneath it. A `ReviewedPR` is rewritten every
    /// time findings are posted, so comparing whole routes would lose the place in a list.
    var key: String {
        switch self {
        case .review(let review): "review-\(review.id)"
        case .pullRequest(let item): "pr-\(item.selectionIdentity)"
        case .reviewProgress(let prNumber, let repoPath): "progress-\(repoPath)#\(prNumber)"
        }
    }
}

extension Array where Element == DetailRoute {
    /// One route per key, in first-seen order. Previous and Next find the open route by key, so a
    /// repeated key made Next land on the same place again and never move past it.
    func uniquedByKey() -> [DetailRoute] {
        var seen = Set<String>()
        return filter { seen.insert($0.key).inserted }
    }
}

/// Both columns at once, which is what Back and Forward restore.
struct AppLocation: Hashable {
    var list: SidebarSelection
    var detail: DetailRoute?

    init(_ list: SidebarSelection, detail: DetailRoute? = nil) {
        self.list = list
        self.detail = detail
    }
}

/// Manages navigation history for back/forward functionality
/// Similar to browser or VS Code navigation
@MainActor
@Observable
final class NavigationHistory {
    /// Maximum history size to prevent unbounded growth
    private static let maxHistorySize = 50

    /// Stack of visited places
    private(set) var history: [AppLocation] = []

    /// Current position in history (0-based index)
    private(set) var currentIndex: Int = -1

    /// Flag to prevent recording navigation during back/forward
    private var isNavigating = false

    /// Whether back navigation is available
    var canGoBack: Bool {
        currentIndex > 0
    }

    /// Whether forward navigation is available
    var canGoForward: Bool {
        currentIndex < history.count - 1
    }

    /// Record a new navigation (user-initiated change of list or detail)
    /// - Parameter location: The place to record
    /// - Returns: true if it was recorded, false if skipped
    @discardableResult
    func push(_ location: AppLocation) -> Bool {
        // Skip if we're in the middle of programmatic navigation
        guard !isNavigating else { return false }

        // Skip if this is the same place we already are
        if currentIndex >= 0, currentIndex < history.count {
            if history[currentIndex] == location {
                return false
            }
        }

        // Truncate forward history when pushing new item
        if currentIndex < history.count - 1 {
            history = Array(history.prefix(currentIndex + 1))
        }

        history.append(location)
        currentIndex = history.count - 1

        // Trim history if too large
        if history.count > Self.maxHistorySize {
            let overflow = history.count - Self.maxHistorySize
            history.removeFirst(overflow)
            currentIndex -= overflow
        }

        return true
    }

    /// Navigate back in history
    /// - Returns: The place to navigate to, or nil if can't go back
    func back() -> AppLocation? {
        guard canGoBack else { return nil }

        isNavigating = true
        defer { isNavigating = false }

        currentIndex -= 1
        return history[currentIndex]
    }

    /// Navigate forward in history
    /// - Returns: The place to navigate to, or nil if can't go forward
    func forward() -> AppLocation? {
        guard canGoForward else { return nil }

        isNavigating = true
        defer { isNavigating = false }

        currentIndex += 1
        return history[currentIndex]
    }

    /// Clear all history
    func clear() {
        history.removeAll()
        currentIndex = -1
    }

    /// Remove invalid entries (e.g., deleted items) from history
    /// - Parameter isValid: Closure that returns true if a selection is still valid
    func pruneInvalid(where isValid: (AppLocation) -> Bool) {
        let validHistory = history.enumerated().filter { isValid($0.element) }

        // Find new index for current position
        var newIndex = -1
        for (originalIndex, _) in validHistory {
            if originalIndex <= currentIndex {
                newIndex += 1
            }
        }

        history = validHistory.map { $0.element }
        currentIndex = max(-1, min(newIndex, history.count - 1))
    }
}
