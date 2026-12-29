import Foundation
import Testing
@testable import Verdi

@Suite("Relative ages against a fixed clock")
struct RelativeAgeFormatTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    @Test("An age keeps two units and does not depend on today's date")
    func twoUnits() {
        let age = RelativeAgeFormat.age(from: date("2021-02-01T00:00:00Z"), to: date("2024-01-10T00:00:00Z"),
                                        calendar: calendar)
        #expect(age == "2 yrs, 11 mths")
    }

    @Test("A date after the reference gives the same age as one before it")
    func symmetric() {
        let reference = date("2024-01-10T00:00:00Z")
        let earlier = RelativeAgeFormat.age(from: date("2024-01-09T21:00:00Z"), to: reference, calendar: calendar)
        let later = RelativeAgeFormat.age(from: date("2024-01-10T03:00:00Z"), to: reference, calendar: calendar)
        #expect(earlier.hasPrefix("3 "))
        #expect(later == earlier)
    }

    @Test("The numeric form says how long ago, measured from the reference")
    func numeric() {
        let text = RelativeAgeFormat.numeric(date("2024-01-08T00:00:00Z"), relativeTo: date("2024-01-10T00:00:00Z"),
                                             locale: Locale(identifier: "en_GB"))
        #expect(text == "2 days ago")
    }

    @MainActor
    @Test("Without a reference date the live clock applies")
    func productionDefault() {
        #expect(RelativeAgeClock.referenceDate == nil)
    }
}
