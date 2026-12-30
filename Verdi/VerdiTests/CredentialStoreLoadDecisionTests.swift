import Testing
import Foundation
import Security
@testable import Verdi

/// The cold-load rules for the unified Keychain item, tested without touching the Keychain.
@Suite("Credential Store Load Decision Tests")
struct CredentialStoreLoadDecisionTests {
    private static let current = ["instance_token": "current-token", "profile_name": "Work"]

    @Test("An existing item is used as it is")
    func existingItemIsUsed() {
        #expect(CredentialStore.unifiedLoadDecision(currentStatus: errSecSuccess, current: Self.current)
                == .use(Self.current))
        #expect(CredentialStore.unifiedLoadDecision(currentStatus: errSecSuccess, current: [:]) == .use([:]))
    }

    @Test("A missing item, or one that does not decode, is absent")
    func missingOrUndecodableItemIsAbsent() {
        #expect(CredentialStore.unifiedLoadDecision(currentStatus: errSecItemNotFound, current: nil) == .absent)
        #expect(CredentialStore.unifiedLoadDecision(currentStatus: errSecSuccess, current: nil) == .absent)
    }

    @Test("A read that fails for any reason but not-found writes nothing",
          arguments: [errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled])
    func failedReadWritesNothing(status: OSStatus) {
        #expect(CredentialStore.unifiedLoadDecision(currentStatus: status, current: nil) == .unreadable)
    }
}
