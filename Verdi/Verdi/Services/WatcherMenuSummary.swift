import Foundation

/// What the watcher's menu bar item says on its first line.
enum WatcherMenuSummary {
    /// - Parameters:
    ///   - queued: PRs waiting for their turn in the current check
    ///   - nextCheck: when the loop wakes next; nil while the watcher is stopped or checking
    ///   - problems: repositories the last check could not read
    static func text(queued: Int, isPaused: Bool, isChecking: Bool, nextCheck: Date?, problems: Int = 0) -> String {
        if isPaused { return "Paused" }
        var parts = [queued == 0 ? "Nothing queued" : "\(queued) queued"]
        if problems > 0 {
            parts.append(problems == 1 ? "1 repository not checked" : "\(problems) repositories not checked")
        }
        if isChecking {
            parts.append("checking now")
        } else if let nextCheck {
            parts.append("next check \(nextCheck.formatted(date: .omitted, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }
}

/// The Dock icon's badge: the queue count, and nothing at all while the queue is empty.
enum DockBadge {
    static func label(for count: Int) -> String? {
        count > 0 ? "\(count)" : nil
    }
}
