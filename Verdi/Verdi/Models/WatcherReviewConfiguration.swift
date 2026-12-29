import Foundation

/// What the watcher reviews a PR with. The repository default runs what a click on Review would
/// run for that repository; a named configuration runs that one in every watched repository.
enum WatcherReviewConfiguration: Hashable, Sendable {
    case repositoryDefault
    case preset(UUID)

    static let storageKey = "watch.reviewConfiguration"

    /// Anything but a preset id, including nothing saved yet, reads as the repository default
    init(storageValue: String?) {
        if let storageValue, let id = UUID(uuidString: storageValue) {
            self = .preset(id)
        } else {
            self = .repositoryDefault
        }
    }

    var storageValue: String {
        switch self {
        case .repositoryDefault: "repositoryDefault"
        case .preset(let id): id.uuidString
        }
    }

    /// What the watcher hands to `HeadlessPRReview.reviewPR`. Quick keeps the forced quick plan
    /// and low effort the watcher always used, so choosing it costs what it cost before. A preset
    /// deleted since it was chosen falls through to the repository default inside the review.
    var reviewArguments: (presetId: UUID?, tierOverride: ReviewTier?, effortOverride: String?) {
        switch self {
        case .repositoryDefault: (nil, nil, nil)
        case .preset(let id) where id == BuiltInPresets.quickID: (id, .quick, "low")
        case .preset(let id): (id, nil, nil)
        }
    }
}
