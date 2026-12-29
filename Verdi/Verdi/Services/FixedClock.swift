import Foundation

/// Clock seam: the fixture binary (`FIXTURE_RUNTIME`) freezes time to the scenario's
/// fixed date, otherwise the real date. Production compiles only the real path.
/// Use this everywhere the app calls `Date()` for display, sorting, or scheduling.
enum FixedClock {
    nonisolated static var now: Date {
#if FIXTURE_RUNTIME
        if let ctx = fixtureContext {
            return ctx.clock
        }
#endif
        return Date()
    }

    /// A Date() replacement that respects the fixture clock.
    nonisolated static func date() -> Date { now }

    /// For Task.sleep and scheduling — still uses real time so the app doesn't hang.
    static func sleep(for seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}