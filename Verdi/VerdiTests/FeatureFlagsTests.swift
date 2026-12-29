import Testing
import Foundation
@testable import Verdi

/// Unit tests for FeatureFlags functionality
@Suite("Feature Flags Tests")
struct FeatureFlagsTests {

    // MARK: - Default Values Tests

    @Suite("Default Values")
    @MainActor
    struct DefaultValueTests {

        @Test("All features enabled by default")
        func allFeaturesEnabledByDefault() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.defaults1")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.defaults1")

            let flags = FeatureFlags(defaults: testDefaults)

            #expect(flags.githubEnabled == true)
            #expect(flags.prReviewEnabled == true)
            #expect(flags.batchPRReviewEnabled == true)
            #expect(flags.teamQueryFilterEnabled == true)
            #expect(flags.ticketPrefixQueryFilterEnabled == true)
        }
    }

    // MARK: - GitHub Auth Mode Tests

    @Suite("GitHub Auth Mode")
    @MainActor
    struct GitHubAuthModeTests {

        private func freshDefaults(_ name: String) -> UserDefaults {
            let defaults = UserDefaults(suiteName: name)!
            defaults.removePersistentDomain(forName: name)
            return defaults
        }

        @Test("Defaults to the gh CLI session")
        func defaultsToGHCLI() {
            let defaults = freshDefaults("test.featureflags.authmode1")
            let flags = FeatureFlags(defaults: defaults)
            #expect(flags.githubAuthMode == .ghCLI)
            #expect(GitHubAuthMode.current(defaults: defaults) == .ghCLI)
        }

        @Test("Selected mode persists across instances")
        func modePersists() {
            let defaults = freshDefaults("test.featureflags.authmode2")
            let flags1 = FeatureFlags(defaults: defaults)
            flags1.githubAuthMode = .ghCLIWithToken

            let flags2 = FeatureFlags(defaults: defaults)
            #expect(flags2.githubAuthMode == .ghCLIWithToken)
            #expect(defaults.string(forKey: GitHubAuthMode.defaultsKey) == "ghCLIWithToken")
        }

        @Test("Legacy preferRESTAPI = true migrates to REST mode and removes the old key")
        func legacyTrueMigratesToREST() {
            let defaults = freshDefaults("test.featureflags.authmode3")
            defaults.set(true, forKey: GitHubAuthMode.legacyPreferRESTAPIKey)

            let flags = FeatureFlags(defaults: defaults)
            #expect(flags.githubAuthMode == .restAPI)
            #expect(defaults.object(forKey: GitHubAuthMode.legacyPreferRESTAPIKey) == nil)
            #expect(defaults.string(forKey: GitHubAuthMode.defaultsKey) == "restAPI")
        }

        @Test("Legacy preferRESTAPI = false migrates to gh CLI mode")
        func legacyFalseMigratesToGHCLI() {
            let defaults = freshDefaults("test.featureflags.authmode4")
            defaults.set(false, forKey: GitHubAuthMode.legacyPreferRESTAPIKey)

            #expect(GitHubAuthMode.current(defaults: defaults) == .ghCLI)
            #expect(defaults.object(forKey: GitHubAuthMode.legacyPreferRESTAPIKey) == nil)
        }

        @Test("Unknown stored value falls back to gh CLI")
        func unknownValueFallsBack() {
            let defaults = freshDefaults("test.featureflags.authmode5")
            defaults.set("something-else", forKey: GitHubAuthMode.defaultsKey)
            #expect(GitHubAuthMode.current(defaults: defaults) == .ghCLI)
        }

        @Test("Reset returns to gh CLI mode")
        func resetReturnsToGHCLI() {
            let defaults = freshDefaults("test.featureflags.authmode6")
            let flags = FeatureFlags(defaults: defaults)
            flags.githubAuthMode = .restAPI
            flags.resetToDefaults()
            #expect(flags.githubAuthMode == .ghCLI)
        }

        @Test("Only token modes require a token")
        func requiresToken() {
            #expect(GitHubAuthMode.ghCLI.requiresToken == false)
            #expect(GitHubAuthMode.ghCLIWithToken.requiresToken == true)
            #expect(GitHubAuthMode.restAPI.requiresToken == true)
        }
    }

    // MARK: - Persistence Tests

    @Suite("Persistence")
    @MainActor
    struct PersistenceTests {

        @Test("GitHub flag persists")
        func githubFlagPersists() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.persist2")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.persist2")

            let flags1 = FeatureFlags(defaults: testDefaults)
            flags1.githubEnabled = false

            let flags2 = FeatureFlags(defaults: testDefaults)
            #expect(flags2.githubEnabled == false)
        }

        @Test("PR Review flag persists")
        func prReviewFlagPersists() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.persist4")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.persist4")

            let flags1 = FeatureFlags(defaults: testDefaults)
            flags1.prReviewEnabled = false

            let flags2 = FeatureFlags(defaults: testDefaults)
            #expect(flags2.prReviewEnabled == false)
        }

        @Test("Batch PR Review flag persists")
        func batchPRReviewFlagPersists() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.persist5")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.persist5")

            let flags1 = FeatureFlags(defaults: testDefaults)
            flags1.batchPRReviewEnabled = false

            let flags2 = FeatureFlags(defaults: testDefaults)
            #expect(flags2.batchPRReviewEnabled == false)
        }

        @Test("Query filter flags persist")
        func queryFilterFlagsPersist() {
            let defaults = UserDefaults(suiteName: "test.featureflags.queryfilters")!
            defaults.removePersistentDomain(forName: "test.featureflags.queryfilters")

            let flags1 = FeatureFlags(defaults: defaults)
            flags1.teamQueryFilterEnabled = false
            flags1.ticketPrefixQueryFilterEnabled = false

            let flags2 = FeatureFlags(defaults: defaults)
            #expect(flags2.teamQueryFilterEnabled == false)
            #expect(flags2.ticketPrefixQueryFilterEnabled == false)
        }

        @Test("Multiple flags persist independently")
        func multipleFlagsPersistIndependently() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.persist7")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.persist7")

            let flags1 = FeatureFlags(defaults: testDefaults)
            flags1.githubEnabled = true
            flags1.prReviewEnabled = false
            flags1.batchPRReviewEnabled = true

            let flags2 = FeatureFlags(defaults: testDefaults)
            #expect(flags2.githubEnabled == true)
            #expect(flags2.prReviewEnabled == false)
            #expect(flags2.batchPRReviewEnabled == true)
        }
    }

    // MARK: - Reset Tests

    @Suite("Reset to Defaults")
    @MainActor
    struct ResetTests {

        @Test("Reset restores all flags to true")
        func resetRestoresAllFlags() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.reset1")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.reset1")

            let flags = FeatureFlags(defaults: testDefaults)

            // Disable all flags
            flags.githubEnabled = false
            flags.prReviewEnabled = false
            flags.batchPRReviewEnabled = false
            flags.teamQueryFilterEnabled = false
            flags.ticketPrefixQueryFilterEnabled = false

            // Reset
            flags.resetToDefaults()

            // All should be true
            #expect(flags.githubEnabled == true)
            #expect(flags.prReviewEnabled == true)
            #expect(flags.batchPRReviewEnabled == true)
            #expect(flags.teamQueryFilterEnabled == true)
            #expect(flags.ticketPrefixQueryFilterEnabled == true)
        }

        @Test("Reset persists to UserDefaults")
        func resetPersistsToDefaults() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.reset2")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.reset2")

            let flags1 = FeatureFlags(defaults: testDefaults)
            flags1.githubEnabled = false
            flags1.resetToDefaults()

            // New instance should see reset values
            let flags2 = FeatureFlags(defaults: testDefaults)
            #expect(flags2.githubEnabled == true)
        }
    }

    // MARK: - Computed Properties Tests

    @Suite("Computed Properties")
    @MainActor
    struct ComputedPropertyTests {

        @Test("anyPRReviewEnabled when both enabled")
        func anyPRReviewEnabledBothOn() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed1")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed1")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.prReviewEnabled = true
            flags.batchPRReviewEnabled = true

            #expect(flags.anyPRReviewEnabled == true)
        }

        @Test("anyPRReviewEnabled when only prReview enabled")
        func anyPRReviewEnabledOnlyPR() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed2")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed2")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.prReviewEnabled = true
            flags.batchPRReviewEnabled = false

            #expect(flags.anyPRReviewEnabled == true)
        }

        @Test("anyPRReviewEnabled when only batchPRReview enabled")
        func anyPRReviewEnabledOnlyBatch() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed3")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed3")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.prReviewEnabled = false
            flags.batchPRReviewEnabled = true

            #expect(flags.anyPRReviewEnabled == true)
        }

        @Test("anyPRReviewEnabled when both disabled")
        func anyPRReviewEnabledBothOff() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed4")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed4")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.prReviewEnabled = false
            flags.batchPRReviewEnabled = false

            #expect(flags.anyPRReviewEnabled == false)
        }

        @Test("showReviewedPRsSection when both enabled")
        func showReviewedPRsSectionBothOn() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed5")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed5")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.githubEnabled = true
            flags.prReviewEnabled = true

            #expect(flags.showReviewedPRsSection == true)
        }

        @Test("showReviewedPRsSection when github disabled")
        func showReviewedPRsSectionGithubOff() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed6")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed6")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.githubEnabled = false
            flags.prReviewEnabled = true

            #expect(flags.showReviewedPRsSection == false)
        }

        @Test("showReviewedPRsSection when prReview disabled")
        func showReviewedPRsSectionPRReviewOff() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.computed7")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.computed7")

            let flags = FeatureFlags(defaults: testDefaults)
            flags.githubEnabled = true
            flags.prReviewEnabled = false

            #expect(flags.showReviewedPRsSection == false)
        }
    }

    // MARK: - Shared Instance Tests

    @Suite("Shared Instance")
    @MainActor
    struct SharedInstanceTests {

        @Test("Shared instance exists")
        func sharedInstanceExists() {
            let shared = FeatureFlags.shared
            #expect(shared != nil)
        }

        @Test("Shared instance returns same object")
        func sharedInstanceIsSingleton() {
            let shared1 = FeatureFlags.shared
            let shared2 = FeatureFlags.shared
            #expect(shared1 === shared2)
        }
    }

    // MARK: - Integration Feature Tests

    @Suite("Integration Features")
    @MainActor
    struct IntegrationFeatureTests {

        @Test("integrationFeatures array contains expected features")
        func integrationFeaturesContent() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.integration1")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.integration1")

            let flags = FeatureFlags(defaults: testDefaults)
            let features = flags.integrationFeatures

            // Check that we have the expected git hosting features
            let keys = features.map { $0.key }
            #expect(keys.contains("feature.github.enabled"))
        }

        @Test("aiFeatures array contains PR review features")
        func aiFeaturesContent() {
            let testDefaults = UserDefaults(suiteName: "test.featureflags.aifeatures1")!
            testDefaults.removePersistentDomain(forName: "test.featureflags.aifeatures1")

            let flags = FeatureFlags(defaults: testDefaults)
            let features = flags.aiFeatures

            // Check that we have the expected PR review features
            let keys = features.map { $0.key }
            #expect(keys.contains("feature.prReview.enabled"))
            #expect(keys.contains("feature.batchPRReview.enabled"))
        }
    }
}
