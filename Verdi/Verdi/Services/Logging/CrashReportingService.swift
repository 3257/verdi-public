import Foundation
import SessionReplayKit
import Sentry

/// Provider boundary for crash reporting. Replace `SentryCrashReportingProvider` here to
/// change SDKs without changing logging call sites or the Debug settings UI.
@MainActor
protocol CrashReportingProvider {
    var isConfigured: Bool { get }
    func configure()
    func applyConsent(_ enabled: Bool)
    func log(_ message: String)
    func recordError(_ error: Error, userInfo: [String: Any]?)
    func recordError(domain: String, code: Int, message: String, userInfo: [String: Any]?)
    func setCustomValue(_ value: Any?, forKey key: String)
    func setUserID(_ identifier: String?)
#if DEBUG
    func triggerTestCrash()
#endif
}

@MainActor
protocol CrashReportingSDKLifecycle {
    func start(dsn: String) -> Bool
    func close()
    func addBreadcrumb(message: String, category: String)
    func captureError(domain: String, code: Int)
    func setExtra(_ value: Any?, forKey key: String)
    func setUserID(_ identifier: String?)
}

/// The app-facing entry point. The concrete SDK and its configuration stay behind the provider.
@MainActor
enum CrashReportingService {
    static let shared: any CrashReportingProvider = SentryCrashReportingProvider()
}

enum SentryStartOptions {
    static func apply(to options: Options, dsn: String) {
        options.dsn = dsn
        options.sendDefaultPii = false
        // Both record request URLs, which name the repository and the pull request. Breadcrumbs
        // come from `Logger` only, after `LogRedactor.scrub`.
        options.enableNetworkBreadcrumbs = false
        options.enableCaptureFailedRequests = false
    }
}

@MainActor
private final class SentryCrashReportingSDKLifecycle: CrashReportingSDKLifecycle {
    func start(dsn: String) -> Bool {
        SentrySDK.start { options in
            SentryStartOptions.apply(to: options, dsn: dsn)
        }
        return SentrySDK.isEnabled
    }

    func close() {
        SentrySDK.close()
    }

    func addBreadcrumb(message: String, category: String) {
        let breadcrumb = Breadcrumb()
        breadcrumb.message = message
        breadcrumb.category = category
        SentrySDK.addBreadcrumb(breadcrumb)
    }

    func captureError(domain: String, code: Int) {
        SentrySDK.capture(error: NSError(domain: domain, code: code, userInfo: nil))
    }

    func setExtra(_ value: Any?, forKey key: String) {
        SentrySDK.configureScope { scope in
            scope.setExtra(value: value, key: key)
        }
    }

    func setUserID(_ identifier: String?) {
        SentrySDK.setUser(identifier.map { User(userId: $0) })
    }
}

@MainActor
final class SentryCrashReportingProvider: CrashReportingProvider {
    private(set) var isConfigured = false
    private(set) var configurationFailure: String?
    private let dsn: String?
    private let hasConsent: () -> Bool
    private let sdk: any CrashReportingSDKLifecycle
    private let recordLocally: (Error, [String: Any]?) -> Void

    init(
        dsn: String? = Bundle.main.object(forInfoDictionaryKey: "SENTRY_DSN") as? String,
        hasConsent: @escaping () -> Bool = { TelemetryConsent.shared.isEnabled },
        sdk: (any CrashReportingSDKLifecycle)? = nil,
        recordLocally: @escaping (Error, [String: Any]?) -> Void = { error, context in
            let stringContext = context?.compactMapValues { String(describing: $0) } ?? [:]
            Task {
                SessionRecorder.shared.recordError(
                    category: "NonFatal",
                    message: error.localizedDescription,
                    context: stringContext
                )
            }
        }
    ) {
        self.dsn = dsn?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hasConsent = hasConsent
        self.sdk = sdk ?? SentryCrashReportingSDKLifecycle()
        self.recordLocally = recordLocally
    }

    func configure() {
        guard hasConsent() else { return }
        startIfConfigured()
    }

    func applyConsent(_ enabled: Bool) {
        guard enabled else {
            if isConfigured {
                sdk.close()
                isConfigured = false
            }
            return
        }
        startIfConfigured()
    }

    private func startIfConfigured() {
        guard !isConfigured else { return }
        guard let dsn, !dsn.isEmpty else { return }
        guard Self.isValidDSN(dsn) else {
            recordConfigurationFailure()
            return
        }

        isConfigured = sdk.start(dsn: dsn)
        if isConfigured {
            configurationFailure = nil
        } else {
            recordConfigurationFailure()
        }
    }

    private func recordConfigurationFailure() {
        let message = "Crash reporting could not initialize. Check SENTRY_DSN in the local build configuration."
        configurationFailure = message
        Logger.warning("CrashReporting", message)
    }

    private static func isValidDSN(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              let publicKey = components.user, !publicKey.isEmpty,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              let projectID = components.path.split(separator: "/").last,
              !projectID.isEmpty else {
            return false
        }
        return true
    }

    func log(_ message: String) {
        guard isConfigured else { return }
        // Breadcrumbs leave the device. Apply the same scrubber used for session exports so
        // accidental tokens, email addresses, and home paths do not enter telemetry.
        sdk.addBreadcrumb(message: LogRedactor.scrub(message), category: "app")
    }

    func recordError(_ error: Error, userInfo: [String: Any]? = nil) {
        recordLocally(error, userInfo)

        // NSError can carry arbitrary userInfo. Preserve its domain and code for grouping,
        // but keep descriptions and other context in the local session log.
        guard isConfigured else { return }
        let source = error as NSError
        sdk.captureError(domain: source.domain, code: source.code)
    }

    func recordError(domain: String, code: Int, message: String, userInfo: [String: Any]? = nil) {
        let error = NSError(
            domain: "com.verdi.\(domain)",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
        recordError(error, userInfo: userInfo)
    }

    func setCustomValue(_ value: Any?, forKey key: String) {
        guard isConfigured else { return }
        sdk.setExtra(value, forKey: key)
    }

    func setUserID(_ identifier: String?) {
        guard isConfigured else { return }
        sdk.setUserID(identifier)
    }

#if DEBUG
    func triggerTestCrash() {
        fatalError("Test crash triggered for reporting verification")
    }
#endif
}

extension Error {
    @MainActor
    func recordToCrashReporter(domain: String? = nil, userInfo: [String: Any]? = nil) {
        var info = userInfo ?? [:]
        if let domain {
            info["errorDomain"] = domain
        }
        CrashReportingService.shared.recordError(self, userInfo: info)
    }
}
