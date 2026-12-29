import Foundation
import SessionReplayKit

// MARK: - App Actions

/// Type-safe action tracking for Verdi app.
/// Use with `.trackTap(.generateSummary)` or `TypedTrackedButton(.copyToClipboard) { ... }`.
enum AppAction: TrackableAction, Sendable {
    // MARK: - Navigation
    case navigateBack
    case navigateForward
    case selectSidebarItem(name: String)
    case toggleSidebar

    // MARK: - GitHub Actions
    case executeGitHubQuery
    case loadMorePRs
    case selectPR(number: Int)
    case saveGitHubQuery
    case deleteGitHubQuery(name: String)

    // MARK: - PR Review Actions
    case startPRReview(prNumber: Int)
    case startBatchReview(count: Int)
    case cancelReview
    case dismissReview(prNumber: String)
    case postReviewComment

    // MARK: - Summary Actions
    case generateSummary
    case regenerateSummary
    case copyToClipboard
    case copySummaryAsSlack

    // MARK: - Settings Actions
    case saveCredentials(service: String)
    case testConnection(service: String)
    case toggleFeature(name: String)
    case addRepository
    case removeRepository(name: String)

    // MARK: - Debug Actions
    case copySessionLogs
    case clearSessionLogs
    case exportSessionJSONL

    // MARK: - TrackableAction Conformance

    var id: String {
        switch self {
        // Navigation
        case .navigateBack: "nav.back"
        case .navigateForward: "nav.forward"
        case .selectSidebarItem(let name): "nav.sidebar.\(name)"
        case .toggleSidebar: "nav.toggleSidebar"

        // GitHub
        case .executeGitHubQuery: "github.executeQuery"
        case .loadMorePRs: "github.loadMore"
        case .selectPR(let number): "github.selectPR.\(number)"
        case .saveGitHubQuery: "github.saveQuery"
        case .deleteGitHubQuery(let name): "github.deleteQuery.\(name)"

        // PR Review
        case .startPRReview(let prNumber): "review.start.\(prNumber)"
        case .startBatchReview(let count): "review.batch.\(count)"
        case .cancelReview: "review.cancel"
        case .dismissReview(let prNumber): "review.dismiss.\(prNumber)"
        case .postReviewComment: "review.postComment"

        // Summary
        case .generateSummary: "summary.generate"
        case .regenerateSummary: "summary.regenerate"
        case .copyToClipboard: "summary.copy"
        case .copySummaryAsSlack: "summary.copySlack"

        // Settings
        case .saveCredentials(let service): "settings.saveCredentials.\(service)"
        case .testConnection(let service): "settings.testConnection.\(service)"
        case .toggleFeature(let name): "settings.toggleFeature.\(name)"
        case .addRepository: "settings.addRepository"
        case .removeRepository(let name): "settings.removeRepository.\(name)"

        // Debug
        case .copySessionLogs: "debug.copyLogs"
        case .clearSessionLogs: "debug.clearLogs"
        case .exportSessionJSONL: "debug.exportJSONL"
        }
    }

    var label: String? {
        switch self {
        // Navigation
        case .navigateBack: "Back"
        case .navigateForward: "Forward"
        case .selectSidebarItem(let name): name
        case .toggleSidebar: "Toggle Sidebar"

        // GitHub
        case .executeGitHubQuery: "Search PRs"
        case .loadMorePRs: "Load More"
        case .selectPR(let number): "PR #\(number)"
        case .saveGitHubQuery: "Save Query"
        case .deleteGitHubQuery: "Delete Query"

        // PR Review
        case .startPRReview(let prNumber): "Review PR #\(prNumber)"
        case .startBatchReview(let count): "Review \(count) PRs"
        case .cancelReview: "Cancel Review"
        case .dismissReview: "Dismiss Review"
        case .postReviewComment: "Post Comment"

        // Summary
        case .generateSummary: "Generate Summary"
        case .regenerateSummary: "Regenerate"
        case .copyToClipboard: "Copy"
        case .copySummaryAsSlack: "Copy as Slack"

        // Settings
        case .saveCredentials(let service): "Save \(service) Credentials"
        case .testConnection(let service): "Test \(service) Connection"
        case .toggleFeature(let name): "Toggle \(name)"
        case .addRepository: "Add Repository"
        case .removeRepository: "Remove Repository"

        // Debug
        case .copySessionLogs: "Copy Logs"
        case .clearSessionLogs: "Clear Logs"
        case .exportSessionJSONL: "Export JSONL"
        }
    }
}
