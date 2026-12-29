import Testing
import Foundation
import Security
@testable import Verdi

/// The cold-load rules for the unified Keychain item, tested without touching the Keychain.
@Suite("Credential Store Load Decision Tests")
struct CredentialStoreLoadDecisionTests {
    private static let current = ["instance_token": "current-token", "profile_name": "Work"]
    private static let legacy = ["instance_token": "legacy-token", "github_repo": "acme/app"]

    private func decide(_ currentStatus: OSStatus, _ current: [String: String]?,
                        _ legacyStatus: OSStatus, _ legacy: [String: String]?) -> CredentialStore.UnifiedLoadDecision {
        CredentialStore.unifiedLoadDecision(currentStatus: currentStatus, current: current,
                                            legacyStatus: legacyStatus, legacy: legacy)
    }

    @Test("An existing current item wins and is not merged with or rewritten from the legacy item")
    func currentItemWins() {
        #expect(decide(errSecSuccess, Self.current, errSecSuccess, Self.legacy)
                == .use(Self.current, writeCurrent: false, deleteLegacy: true))
        #expect(decide(errSecSuccess, Self.current, errSecItemNotFound, nil)
                == .use(Self.current, writeCurrent: false, deleteLegacy: false))
    }

    @Test("A token deleted from the current item does not come back from the legacy item")
    func deletedTokenStaysDeleted() {
        #expect(decide(errSecSuccess, [:], errSecSuccess, Self.legacy)
                == .use([:], writeCurrent: false, deleteLegacy: true))
    }

    @Test("The legacy item migrates only while the current item is absent, then is deleted")
    func legacyMigratesOnce() {
        #expect(decide(errSecItemNotFound, nil, errSecSuccess, Self.legacy)
                == .use(Self.legacy, writeCurrent: true, deleteLegacy: true))
        #expect(decide(errSecItemNotFound, nil, errSecItemNotFound, nil) == .absent)
    }

    @Test("A current read that fails for any reason but not-found writes nothing",
          arguments: [errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled])
    func failedCurrentReadWritesNothing(status: OSStatus) {
        #expect(decide(status, nil, errSecSuccess, Self.legacy) == .unreadable)
        #expect(decide(status, nil, errSecItemNotFound, nil) == .unreadable)
    }

    @Test("A failed legacy read blocks migration but not an existing current item")
    func failedLegacyRead() {
        #expect(decide(errSecItemNotFound, nil, errSecInteractionNotAllowed, nil) == .unreadable)
        #expect(decide(errSecSuccess, Self.current, errSecInteractionNotAllowed, nil)
                == .use(Self.current, writeCurrent: false, deleteLegacy: false))
    }

    @Test("A current item that does not decode is replaced from the legacy item")
    func undecodableCurrentItem() {
        #expect(decide(errSecSuccess, nil, errSecSuccess, Self.legacy)
                == .use(Self.legacy, writeCurrent: true, deleteLegacy: true))
        #expect(decide(errSecSuccess, nil, errSecItemNotFound, nil) == .absent)
    }
}
