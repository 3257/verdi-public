import Foundation
import SessionReplayKit

// MARK: - App Screens

/// Type-safe screen tracking for Verdi app.
/// Use with `.trackScreen(.dashboard)` or `.trackScreen(.settings(.debug))`.
enum AppScreen: TrackableScreen, Sendable {
    case dashboard
    case savedQuery(name: String, type: QueryType)
    case github(GitHubScreen)
    case settings(SettingsScreen)
    case reviewedPRs
    case reviewedPR(prNumber: String, repo: String)

    enum QueryType: String, Sendable {
        case github = "GitHub"
    }

    // MARK: - GitHub Screens

    enum GitHubScreen: TrackableScreen, Sendable {
        case query
        case results
        case detail(prNumber: Int, repo: String)
        case prReview(prNumber: Int, repo: String)

        var name: String {
            switch self {
            case .query: "GitHubQuery"
            case .results: "GitHubResults"
            case .detail: "GitHubDetail"
            case .prReview: "PRReview"
            }
        }

        var route: [String] {
            switch self {
            case .query: ["Dashboard", "GitHub", "Query"]
            case .results: ["Dashboard", "GitHub", "Results"]
            case .detail: ["Dashboard", "GitHub", "Detail"]
            case .prReview: ["Dashboard", "GitHub", "PRReview"]
            }
        }

        var displayData: [String: String] {
            switch self {
            case .detail(let prNumber, let repo):
                ["prNumber": "\(prNumber)", "repo": repo]
            case .prReview(let prNumber, let repo):
                ["prNumber": "\(prNumber)", "repo": repo]
            default:
                [:]
            }
        }
    }

    // MARK: - Settings Screens

    enum SettingsScreen: TrackableScreen, Sendable {
        case main
        case credentials
        case repositories
        case general
        case layout
        case review
        case watch
        case notes
        case debug
        case health
        case insights
        case about

        var name: String {
            switch self {
            case .main: "Settings"
            case .credentials: "Settings/Credentials"
            case .repositories: "Settings/Repositories"
            case .general: "Settings/General"
            case .layout: "Settings/Layout"
            case .review: "Settings/Review"
            case .watch: "Settings/Watch"
            case .notes: "Settings/Notes"
            case .debug: "Settings/Debug"
            case .health: "Settings/Health"
            case .insights: "Settings/Insights"
            case .about: "Settings/About"
            }
        }

        var route: [String] {
            switch self {
            case .main: ["Settings"]
            case .credentials: ["Settings", "Credentials"]
            case .repositories: ["Settings", "Repositories"]
            case .general: ["Settings", "General"]
            case .layout: ["Settings", "Layout"]
            case .review: ["Settings", "Review"]
            case .watch: ["Settings", "Watch"]
            case .notes: ["Settings", "Notes"]
            case .debug: ["Settings", "Debug"]
            case .health: ["Settings", "Health"]
            case .insights: ["Settings", "Insights"]
            case .about: ["Settings", "About"]
            }
        }
    }

    // MARK: - TrackableScreen Conformance

    var name: String {
        switch self {
        case .dashboard:
            "Dashboard"
        case .savedQuery(let name, _):
            "SavedQuery:\(name)"
        case .github(let screen):
            screen.name
        case .settings(let screen):
            screen.name
        case .reviewedPRs:
            "ReviewedPRsList"
        case .reviewedPR:
            "ReviewedPRDetail"
        }
    }

    var route: [String] {
        switch self {
        case .dashboard:
            ["Dashboard"]
        case .savedQuery(let name, _):
            ["Dashboard", "SavedQuery:\(name)"]
        case .github(let screen):
            screen.route
        case .settings(let screen):
            screen.route
        case .reviewedPRs:
            ["Dashboard", "ReviewedPRsList"]
        case .reviewedPR(let prNumber, _):
            ["Dashboard", "ReviewedPRsList", "ReviewedPR:\(prNumber)"]
        }
    }

    var displayData: [String: String] {
        switch self {
        case .dashboard:
            [:]
        case .savedQuery(let name, let type):
            ["queryName": name, "queryType": type.rawValue]
        case .github(let screen):
            screen.displayData
        case .settings:
            [:]
        case .reviewedPRs:
            [:]
        case .reviewedPR(let prNumber, let repo):
            ["prNumber": prNumber, "repo": repo]
        }
    }
}
