import Foundation
import Observation

/// The user's single opt-in for diagnostics and any future usage signals.
@Observable
@MainActor
final class TelemetryConsent {
    static let shared = TelemetryConsent()
    static let defaultsKey = "privacy.helpImproveVerdi"

    private let defaults: UserDefaults
    private let applyConsent: (Bool) -> Void
    private(set) var isEnabled: Bool
    private(set) var hasAnswered: Bool

    init(
        defaults: UserDefaults = .standard,
        applyConsent: @escaping (Bool) -> Void = { CrashReportingService.shared.applyConsent($0) }
    ) {
        self.defaults = defaults
        self.applyConsent = applyConsent
        isEnabled = defaults.bool(forKey: Self.defaultsKey)
        hasAnswered = defaults.object(forKey: Self.defaultsKey) != nil
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.defaultsKey)
        isEnabled = enabled
        hasAnswered = true
        applyConsent(enabled)
    }

    /// Skipping first-run setup is an explicit decline; no diagnostic data leaves the Mac.
    func recordDefaultDeclineIfNeeded() {
        guard !hasAnswered else { return }
        setEnabled(false)
    }
}
