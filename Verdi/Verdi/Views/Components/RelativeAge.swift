import SwiftUI

/// The moment relative ages ("2 yrs, 11 mths") are measured from.
///
/// `nil`, the production value, means the live clock. The fixture app sets its fixed clock here
/// once at launch, before any window opens, so golden captures do not drift with the calendar.
/// SwiftUI's `Text(_:style: .relative)` always reads the system clock and cannot be pinned.
@MainActor
enum RelativeAgeClock {
    static var referenceDate: Date?
}

extension Text {
    /// The age of `date`, like `Text(date, style: .relative)`, measured from
    /// `RelativeAgeClock.referenceDate` when one is set.
    @MainActor
    static func age(since date: Date) -> Text {
        guard let reference = RelativeAgeClock.referenceDate else {
            return Text(date, style: .relative)
        }
        return Text(RelativeAgeFormat.age(from: date, to: reference))
    }
}

enum RelativeAgeFormat {
    /// Two units in the abbreviated style SwiftUI's relative text uses, e.g. "2 yrs, 11 mths".
    static func age(from date: Date, to reference: Date, calendar: Calendar = .current) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = [.year, .month, .weekOfMonth, .day, .hour, .minute, .second]
        return formatter.string(from: min(date, reference), to: max(date, reference)) ?? ""
    }

    /// "2 years ago", like `date.formatted(.relative(presentation: .numeric))`.
    static func numeric(_ date: Date, relativeTo reference: Date, locale: Locale = .current) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .numeric
        return formatter.localizedString(for: date, relativeTo: reference)
    }
}
