import Foundation

/// Unit for a query's time window ("last 2 weeks"); the raw value is what saved queries store
enum TimeUnit: String, CaseIterable {
    case days
    case weeks
    case months
    case years
}
