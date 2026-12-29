import Foundation
import Testing
@testable import Verdi

@Suite(.serialized)
@MainActor
struct TelemetryConsentTests {
    @Test("Consent defaults off until answered")
    func defaultsOffUntilAnswered() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let consent = TelemetryConsent(defaults: defaults, applyConsent: { _ in })

        #expect(!consent.isEnabled)
        #expect(!consent.hasAnswered)
    }

    @Test("Opt-in is persisted and restored")
    func optInPersists() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let consent = TelemetryConsent(defaults: defaults, applyConsent: { _ in })
        consent.setEnabled(true)
        let restored = TelemetryConsent(defaults: defaults, applyConsent: { _ in })

        #expect(restored.isEnabled)
        #expect(restored.hasAnswered)
    }

    @Test("Skipping setup records a default decline")
    func skippingRecordsDefaultDecline() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var applied: [Bool] = []
        let consent = TelemetryConsent(defaults: defaults, applyConsent: { applied.append($0) })
        consent.recordDefaultDeclineIfNeeded()
        consent.recordDefaultDeclineIfNeeded()

        #expect(!consent.isEnabled)
        #expect(consent.hasAnswered)
        #expect(defaults.object(forKey: TelemetryConsent.defaultsKey) as? Bool == false)
        #expect(applied == [false])
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "TelemetryConsentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}

@Suite(.serialized)
@MainActor
struct CrashReportingProviderTests {
    @Test("Missing DSN leaves reporting unconfigured")
    func missingDSNDoesNotStartSDK() {
        let sdk = FakeSDKLifecycle()
        let provider = SentryCrashReportingProvider(dsn: nil, hasConsent: { true }, sdk: sdk)

        provider.configure()

        #expect(!provider.isConfigured)
        #expect(sdk.startCount == 0)
    }

    @Test("Consent opt-in, opt-out, and re-enable control SDK lifecycle")
    func consentControlsSDKLifecycle() {
        let sdk = FakeSDKLifecycle()
        var hasConsent = false
        let provider = SentryCrashReportingProvider(
            dsn: "https://public@example.ingest.sentry.io/1",
            hasConsent: { hasConsent },
            sdk: sdk
        )

        provider.configure()
        #expect(sdk.startCount == 0)
        #expect(!provider.isConfigured)

        hasConsent = true
        provider.applyConsent(true)
        #expect(provider.isConfigured)
        #expect(sdk.startCount == 1)

        hasConsent = false
        provider.applyConsent(false)
        #expect(!provider.isConfigured)
        #expect(sdk.closeCount == 1)

        hasConsent = true
        provider.applyConsent(true)
        #expect(provider.isConfigured)
        #expect(sdk.startCount == 2)
    }

    @Test("Failed SDK initialization stays unconfigured and can be retried")
    func failedInitializationCanBeRetried() {
        let sdk = FakeSDKLifecycle(startResult: false)
        let provider = SentryCrashReportingProvider(
            dsn: "https://public@example.ingest.sentry.io/1",
            hasConsent: { true },
            sdk: sdk
        )

        provider.configure()
        #expect(!provider.isConfigured)
        #expect(provider.configurationFailure != nil)
        #expect(sdk.startCount == 1)

        sdk.startResult = true
        provider.applyConsent(true)
        #expect(provider.isConfigured)
        #expect(provider.configurationFailure == nil)
        #expect(sdk.startCount == 2)
    }

    @Test("Malformed DSN is rejected without passing it to the SDK")
    func malformedDSNIsRejected() {
        let sdk = FakeSDKLifecycle()
        let provider = SentryCrashReportingProvider(
            dsn: "not-a-dsn",
            hasConsent: { true },
            sdk: sdk
        )

        provider.configure()

        #expect(!provider.isConfigured)
        #expect(provider.configurationFailure != nil)
        #expect(sdk.startCount == 0)
    }

    @Test("Configured provider sends only sanitized error identity and delegates SDK operations")
    func reportingUsesSanitizedSDKBoundary() {
        let sdk = FakeSDKLifecycle()
        var localErrors: [(String, [String: Any]?)] = []
        let provider = SentryCrashReportingProvider(
            dsn: "https://public@example.ingest.sentry.io/1",
            hasConsent: { true },
            sdk: sdk,
            recordLocally: { error, context in
                localErrors.append((error.localizedDescription, context))
            }
        )
        provider.configure()

        let error = NSError(
            domain: "FixtureDomain",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "private error detail", "email": "person@example.test"]
        )
        provider.recordError(error, userInfo: ["token": "fixture-secret"])
        provider.log("fixture breadcrumb ghp_123456789012345678901234567890 person@example.test /Users/alice/project")
        provider.setCustomValue("fixture value", forKey: "fixture-key")
        provider.setUserID("fixture-user")

        #expect(localErrors.count == 1)
        #expect(localErrors.first?.0 == "private error detail")
        #expect(localErrors.first?.1?["token"] as? String == "fixture-secret")
        #expect(sdk.capturedErrors.count == 1)
        #expect(sdk.capturedErrors.first?.0 == "FixtureDomain")
        #expect(sdk.capturedErrors.first?.1 == 42)
        #expect(sdk.breadcrumbs.count == 1)
        #expect(sdk.breadcrumbs.first?.0 == "fixture breadcrumb <token> <email> ~/project")
        #expect(sdk.breadcrumbs.first?.1 == "app")
        #expect(sdk.extras["fixture-key"] as? String == "fixture value")
        #expect(sdk.userIDs == ["fixture-user"])
    }

    @MainActor
    private final class FakeSDKLifecycle: CrashReportingSDKLifecycle {
        var startResult: Bool
        private(set) var startCount = 0
        private(set) var closeCount = 0
        private(set) var capturedErrors: [(String, Int)] = []
        private(set) var breadcrumbs: [(String, String)] = []
        private(set) var extras: [String: Any] = [:]
        private(set) var userIDs: [String] = []

        init(startResult: Bool = true) {
            self.startResult = startResult
        }

        func start(dsn: String) -> Bool {
            startCount += 1
            return startResult
        }

        func close() {
            closeCount += 1
        }

        func addBreadcrumb(message: String, category: String) {
            breadcrumbs.append((message, category))
        }

        func captureError(domain: String, code: Int) {
            capturedErrors.append((domain, code))
        }

        func setExtra(_ value: Any?, forKey key: String) {
            extras[key] = value
        }

        func setUserID(_ identifier: String?) {
            if let identifier { userIDs.append(identifier) }
        }
    }
}
