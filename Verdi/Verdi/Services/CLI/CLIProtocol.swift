import Foundation

/// The messages between the `verdi` command line tool and the running app. This file is compiled
/// into both, so it imports Foundation only.
///
/// One connection carries one request: a single line of JSON, answered by a single line of JSON.
/// The app owns every store; the tool never reads or writes the app's files.
enum CLIProtocol {
    /// Raised when a request or response changes shape incompatibly
    static let version = 2
    /// A request or response larger than this is refused, so a stray client cannot grow memory
    static let maxMessageBytes = 8 << 20
    /// Tests and the fixture app point the tool at another socket with this variable
    static let socketEnvironmentKey = "VERDI_SOCKET"
    static let appBundleIdentifier = "com.verdi.app"

    /// `~/Library/Application Support/Verdi/cli.sock`. Fixed on purpose: the app's storage folder
    /// can still be the legacy `WorkSummary` one, which the tool has no way to know.
    static var defaultSocketPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appending(path: "Library/Application Support/Verdi/cli.sock").path
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

struct CLIRequest: Codable, Equatable, Sendable {
    enum Command: String, Codable, Sendable {
        case version
        case review
        case prs
        case reposList = "repos.list"
        case reposAdd = "repos.add"
        case status
        case results
        /// The state of named reviews, asked again and again by `verdi wait`
        case wait
        case stop
        case open
        case doctor
        case reposRemove = "repos.remove"
        case reposSet = "repos.set"
        case watcher
        /// The writes to GitHub; each is a dry run unless `confirm` is set
        case post, approve, comment
        /// Leaves findings out of the post, as Skip does in the review screen; writes nothing to GitHub
        case skip

        var writesToGitHub: Bool {
            switch self {
            case .post, .approve, .comment: true
            case .version, .review, .prs, .reposList, .reposAdd, .status, .results, .wait, .stop, .open,
                 .doctor, .reposRemove, .reposSet, .watcher, .skip: false
            }
        }
    }

    enum Verdict: String, Codable, Sendable {
        case comment, approve
        case requestChanges = "request-changes"
    }

    enum WatcherAction: String, Codable, Sendable {
        case status, pause, resume, check
    }

    var version = CLIProtocol.version
    var command: Command
    /// review: the text that names the pull requests
    var text: String?
    /// review: queue pull requests that already have a review
    var again: Bool?
    /// review: a preset name, used instead of each repository's default
    var preset: String?
    /// prs: only this repository; repos.add: the repository to add
    var repo: String?
    /// prs: every open pull request, not only the ones that need the signed-in person
    var allOpen: Bool?
    /// repos.add: the local clone that reviews read code from
    var localPath: String?
    /// repos.set: earlier owner/repo names of the repository, in command-line order; `none` clears the list
    var previousNames: [String]?
    /// repos.add: let the watcher check this repository; repos.set: watch or stop watching it
    var watch: Bool?
    /// results, wait, stop, open: pull requests as URLs or `owner/repo#123`
    var pullRequests: [String]?
    /// results: every review of the pull request, not only the latest
    var all: Bool?
    /// stop: every queued and running review of the batch queue
    var queue: Bool?
    /// repos.set: enable or disable the repository
    var enabled: Bool?
    /// repos.remove: the caller confirmed the change
    var confirm: Bool?
    /// watcher: what to do; nil shows its state
    var watcherAction: WatcherAction?
    /// wait: how long the tool waits in all. The tool reads it; the app ignores it.
    var timeoutSeconds: Int?
    /// post: findings by id, as `verdi results` shows them; nil means the ones selected in the app
    var findingIds: [String]?
    /// post: the text to post instead of a finding's own, by finding id
    var findingBodies: [String: String]?
    /// post: the review's verdict; nil is a comment
    var verdict: Verdict?
    /// post: the review body; approve: the approval's comment; comment: the comment
    var body: String?
    /// post, approve: go ahead when commits were pushed after the review
    var allowNewCommits: Bool?
    /// post: findings to post although someone already commented near their line
    var postAnyway: [String]?
    /// skip: why the findings were skipped, kept in review memory; nil records no reason
    var reason: String?

    /// True when the request changes the repository list, a repository's settings, the watcher,
    /// or what a saved review posts and what review memory holds. A later review, post or
    /// approval depends on each of these. Reads, queueing a review and stopping one are not included.
    var changesSettingsOrSavedState: Bool {
        switch command {
        case .reposAdd, .reposRemove, .reposSet, .skip: true
        case .watcher: (watcherAction ?? .status) != .status
        case .version, .review, .prs, .reposList, .status, .results, .wait, .stop, .open, .doctor,
             .post, .approve, .comment: false
        }
    }
}

/// Every command answers with this shape. Only the field of the command that ran is set.
struct CLIResponse: Codable, Equatable, Sendable {
    var succeeded: Bool
    var error: String?
    var app: CLIAppInfo?
    var review: CLIReviewResult?
    var pullRequests: [CLIRepositoryPullRequests]?
    var repositories: [CLIRepository]?
    var status: CLIStatus?
    var results: CLIResults?
    var reviewStates: [CLIReviewState]?
    var doctor: [CLIDoctorCheck]?
    var watcher: CLIWatcher?
    /// What a command that changes something did, in one sentence
    var message: String?
    var post: CLIPostResult?

    static func failure(_ message: String) -> CLIResponse {
        CLIResponse(succeeded: false, error: message)
    }
}

struct CLIAppInfo: Codable, Equatable, Sendable {
    var name: String
    var version: String
    var protocolVersion: Int
    /// The offline fixture app answered, not the production app
    var isFixture: Bool
}

struct CLIReviewResult: Codable, Equatable, Sendable {
    var items: [CLIReviewItem]
    /// Pull request links on hosts other than github.com, which Verdi does not review
    var ignoredLinkCount: Int
}

struct CLIReviewItem: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        /// Added to the batch queue
        case queued
        /// A review of it is running
        case running
        /// Already waiting in the batch queue
        case waiting
        /// Has a review, and `--again` was not given
        case skippedReviewed = "skipped-reviewed"
        /// Its latest review covers the current head commit, and `--again` was not given
        case skippedUpToDate = "skipped-up-to-date"
        /// GitHub did not return its title and author
        case unavailable
    }

    /// `owner/repo#123`
    var pullRequest: String
    var url: String
    var title: String?
    var outcome: Outcome
    var detail: String?
}

struct CLIRepositoryPullRequests: Codable, Equatable, Sendable {
    var repo: String
    /// Set when the repository could not be listed; the other repositories are still answered
    var error: String?
    var pullRequests: [CLIPullRequest]
}

struct CLIPullRequest: Codable, Equatable, Sendable {
    enum ReviewState: String, Codable, Sendable {
        case none
        /// The latest review covers the current head commit
        case reviewed
        /// Reviewed, and commits were pushed after that review
        case newCommits = "new-commits"
        case running
        case waiting
    }

    var pullRequest: String
    var number: Int
    var title: String
    var author: String
    var url: String
    var isDraft: Bool
    var updatedAt: Date
    var review: ReviewState
    var reviewedAt: Date?
}

struct CLIRepository: Codable, Equatable, Sendable {
    var repo: String
    var displayName: String
    var isEnabled: Bool
    var isWatched: Bool
    var localPath: String?
    /// Earlier owner/repo names whose review memory counts for this repository; nil when none
    var previousNames: [String]?
    /// The repository's default preset name; nil means the app's selected preset
    var defaultPreset: String?
    /// The provider override; nil means the app's provider
    var provider: String?
}

struct CLIStatus: Codable, Equatable, Sendable {
    var running: [CLIRunningReview]
    var queue: [CLIQueuedReview]
}

struct CLIRunningReview: Codable, Equatable, Sendable {
    var pullRequest: String
    var title: String
    var phase: String
    var startedAt: Date
    var toolCalls: Int
}

struct CLIQueuedReview: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case waiting, running, completed, failed, skipped
    }

    var pullRequest: String
    var title: String
    var state: State
    var detail: String?
}

struct CLIResults: Codable, Equatable, Sendable {
    var pullRequest: String
    var reviews: [CLIReviewRecord]
    /// Findings of the latest review: the app's open copy, with unposted selections and edits,
    /// when that review is open in a window; otherwise the saved review
    var findings: [CLIFinding]
    /// Set when the latest review's agent loaded instruction files that the pull request changes
    var warning: String?
}

struct CLIReviewRecord: Codable, Equatable, Sendable {
    var id: String
    var reviewedAt: Date
    var commitSha: String?
    var title: String
    /// The verdict posted to GitHub, when one was
    var postedVerdict: String?
}

struct CLIFinding: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case open, selected, posted, dismissed
    }

    /// The first 8 characters of the finding's id; enough to name it to `verdi post` or `verdi skip`
    var id: String
    var severity: String
    var file: String?
    var line: Int?
    var title: String
    var body: String
    var state: State
}

struct CLIReviewState: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case waiting, running, completed, failed, stopped, skipped
        /// No review of it is running, queued, or finished since the app started
        case none
    }

    var pullRequest: String
    var state: State
    var detail: String?

    var isFinished: Bool { state != .waiting && state != .running }
}

struct CLIDoctorCheck: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case passed, warning, failed
    }

    var name: String
    var state: State
    var detail: String
}

struct CLIWatcher: Codable, Equatable, Sendable {
    var isRunning: Bool
    var isPaused: Bool
    var isChecking: Bool
    var lastCheck: Date?
    var nextCheck: Date?
    /// `owner/repo#123` of each review the watcher has queued
    var queued: [String]
    var problems: [String]
}

/// What `post`, `approve` and `comment` would send, or sent
struct CLIPostResult: Codable, Equatable, Sendable {
    var pullRequest: String
    /// Nothing was sent: `--confirm` was not given
    var dryRun: Bool
    var verdict: CLIRequest.Verdict?
    /// The commit the findings and verdict are posted against
    var commit: String?
    /// The GitHub account the app posts as, when it could tell
    var account: String?
    var body: String?
    var findings: [CLIPostItem]
    /// Why GitHub took less than was sent, finding by finding; carries no finding text
    var errors: [String]
    var notice: String?
    /// A dry run of `post` or `approve` only: the review's agent loaded instruction files that
    /// the pull request changes
    var warning: String?
}

struct CLIPostItem: Codable, Equatable, Sendable {
    enum Placement: String, Codable, Sendable {
        /// A comment on its line
        case inline
        /// In the review body, because its line is not in the diff GitHub shows
        case body
        /// The diff could not be read; GitHub decides when it is posted
        case unknown
    }

    var id: String
    var title: String
    var location: String?
    var placement: Placement
    var body: String
    var posted: Bool
}
