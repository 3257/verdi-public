import AppKit
import Foundation
import Observation
import SwiftUI

/// The last useful place in the app to return to after relaunching.
struct BrowsingState: Codable, Equatable {
    enum Destination: Codable, Equatable {
        case savedQuery(UUID)
        case reviewedPRs
        case reviewedPR(UUID)
        case reviewsInProgress
        case watcherActivity
    }

    var destination: Destination?
    var queryDrafts: [String: BrowsingQueryDraft] = [:]

    static let initial = BrowsingState(destination: nil)
}

/// Current query controls are a window draft. They never rewrite the saved query or its reminder.
struct BrowsingQueryDraft: Codable, Equatable {
    var repoPath: String
    var ticketPrefix: String
    var states: Set<SavedGitHubQuery.QueryState>
    var timeValue: Int
    var timeUnit: String
    var involvement: QueryInvolvement
    var requestedTeamPaths: Set<String>
}

/// Persists browsing position independently from saved-query definitions and review data.
@MainActor
@Observable
final class BrowsingStateStore {
    static let shared = BrowsingStateStore()

    private static let key = "browsing.lastLocation.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var state: BrowsingState {
        guard let data = defaults.data(forKey: Self.key),
              let state = try? JSONDecoder().decode(BrowsingState.self, from: data) else {
            return .initial
        }
        return state
    }

    func save(destination: BrowsingState.Destination?) {
        var state = self.state
        state.destination = destination
        persist(state)
    }

    func save(queryDraft: BrowsingQueryDraft, for id: UUID) {
        var state = self.state
        state.queryDrafts[id.uuidString] = queryDraft
        persist(state)
    }

    private func persist(_ state: BrowsingState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// Manages window navigation state: history, detail column, and stepping.
/// Extracted from ContentView for testability and separation of concerns.
@MainActor
@Observable
final class WindowNavigator {
    // MARK: - History

    private(set) var history: NavigationHistory = NavigationHistory()

    // MARK: - Detail Column

    /// What the detail column shows. A list in the middle and a thing on the right change
    /// independently: a click in the journal opens a review without closing the journal.
    var detailRoute: DetailRoute?

    /// What the detail column can step through: the rows of the list it was opened from, in the
    /// order they are shown. Every panel supplies its own, so previous and next work the same
    /// whether the right-hand side holds a review, a pull request or a running review.
    var detailSiblings: [DetailRoute] = []

    /// The place Back or Forward just restored. While it is set, a selection change is a restore,
    /// not a new navigation, so the detail column keeps what the history entry named.
    var restoringLocation: AppLocation?

    // MARK: - Selection Change Handling

    /// Call when the sidebar selection changes. Updates detailRoute unless we're restoring.
    func handleSelectionChange(_ newSelection: SidebarSelection?) {
        if restoringLocation == nil {
            if case .reviewedPR(let review) = newSelection {
                detailRoute = .review(review)
            } else {
                detailRoute = nil
            }
        }
        restoringLocation = nil
    }

    /// Opens something in the detail column, leaving the list in the middle alone.
    /// `siblings` is the list it was opened from, which previous and next then walk.
    func open(_ route: DetailRoute, within siblings: [DetailRoute] = []) {
        detailSiblings = siblings
        detailRoute = route
    }

    /// Opens a PR on the right, remembering the list it came from.
    func openPullRequest(_ item: WorkItem, in list: [WorkItem] = []) {
        open(.pullRequest(item), within: list.map { .pullRequest($0) })
    }

    /// Steps the detail column through the list it was opened from.
    func stepDetail(by offset: Int) {
        guard let position = detailPosition else { return }
        let next = position.index - 1 + offset
        guard detailSiblings.indices.contains(next) else { return }
        detailRoute = detailSiblings[next]
    }

    /// Whether the window's first responder edits text: a text field's field editor or a text
    /// view. Those own ⌥← and ⌥→ (move by word), so the detail column must not step on them.
    static func keyBelongsToText(_ firstResponder: NSResponder?) -> Bool {
        firstResponder is NSText
    }

    /// Where the open thing sits in the list it came from, one-based, or nil when it stands alone.
    var detailPosition: (index: Int, total: Int)? {
        guard let key = detailRoute?.key, detailSiblings.count > 1,
              let index = detailSiblings.firstIndex(where: { $0.key == key }) else { return nil }
        return (index + 1, detailSiblings.count)
    }

    /// The PR open on the right, named the way a list row is tagged.
    /// The lists light their row from this, so the previous and next buttons
    /// inside the detail move the highlight too.
    var openPullRequestID: String? {
        if case .pullRequest(let item) = detailRoute { return item.selectionIdentity }
        return nil
    }

    /// The review open on the right, if that is what is open.
    var selectedReviewedPR: ReviewedPR? {
        if case .review(let review) = detailRoute { return review }
        return nil
    }

    /// Selected review from the middle panel list (for two-way binding).
    var selectedReviewFromList: Binding<ReviewedPR?> {
        Binding(
            get: { self.selectedReviewedPR },
            set: { newValue in
                if let review = newValue {
                    self.open(.review(review))
                }
            }
        )
    }

    // MARK: - History Navigation

    /// Navigate back in history.
    func navigateBack() -> AppLocation? {
        history.back()
    }

    /// Navigate forward in history.
    func navigateForward() -> AppLocation? {
        history.forward()
    }

    /// Record a navigation (user-initiated change of list or detail).
    @discardableResult
    func push(_ location: AppLocation) -> Bool {
        history.push(location)
    }

    /// Restore both columns from a history entry without recording it again.
    func apply(_ location: AppLocation) {
        restoringLocation = location
        // The caller will set selection and detailRoute from the returned location
    }

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    // MARK: - Detail Route Changes

    /// Call when detailRoute changes externally (e.g., from a panel). Pushes to history.
    func detailRouteChanged(selection: SidebarSelection?) {
        guard let selection else { return }
        history.push(AppLocation(selection, detail: detailRoute))
        restoringLocation = nil
    }
}
