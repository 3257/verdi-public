import Foundation

/// Utility for formatting relative time intervals
enum TimeFormatting {
    /// Format a date as a human-readable relative time string
    /// - Parameter date: The date to format
    /// - Returns: A string like "just now", "5 min ago", "2 hours ago", "3 days ago"
    static func relativeTimeAgo(from date: Date?) -> String? {
        guard let date = date else { return nil }
        let interval = Date().timeIntervalSince(date)

        if interval < Constants.secondsPerMinute {
            return "just now"
        } else if interval < Constants.secondsPerHour {
            let minutes = Int(interval / Constants.secondsPerMinute)
            return "\(minutes) min ago"
        } else if interval < Constants.secondsPerDay {
            let hours = Int(interval / Constants.secondsPerHour)
            return "\(hours) hour\(hours == 1 ? "" : "s") ago"
        } else {
            let days = Int(interval / Constants.secondsPerDay)
            return "\(days) day\(days == 1 ? "" : "s") ago"
        }
    }
}
