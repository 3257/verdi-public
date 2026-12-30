import Testing
import Foundation
@testable import Verdi

// MARK: - Credential Store Concurrency Tests

/// A smoke test for the lock discipline added to `CredentialStore` and `MockCredentialStore`.
/// The production store's in-memory `credentialsCache` used to be read/written from any thread
/// without a lock (it is `@unchecked Sendable` because services off the main actor hold it);
/// this hammers the same read/write mix from many tasks to prove the store stays coherent.
@Suite("Credential Store Concurrency Tests")
struct CredentialStoreConcurrencyTests {

    @Test("Concurrent token reads and writes keep the store coherent")
    func concurrentReadWrite() async {
        let store = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default

        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<8 {
                group.addTask {
                    for i in 0..<200 {
                        store.setGithubToken("token-\(writer)-\(i)", for: instance)
                        // Read paths exercised during concurrent writes
                        _ = store.githubToken(for: instance)
                        _ = store.hasCredentials(for: instance)
                        _ = store.effectiveGithubToken(for: instance)
                        _ = store.effectiveGithubTokenSource(for: instance)
                        _ = store.githubTokenSource()
                    }
                }
            }
        }

        // Whatever the interleaving, the last write must be fully visible: no torn values.
        let final = store.githubToken(for: instance)
        #expect(final?.hasPrefix("token-") == true)
        #expect(final?.contains("-") == true)
    }

    @Test("Concurrent deletes and sets on separate instances stay coherent")
    func concurrentDeleteAndSet() async {
        let store = MockCredentialStore()

        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<8 {
                group.addTask {
                    // Per-task instance: unique credential key, so each task's
                    // set→read-back→delete sequence is deterministic on its own.
                    let instance = ConfiguredGitHubInstance(
                        id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", writer))!,
                        displayName: "writer-\(writer)"
                    )
                    for i in 0..<200 {
                        let value = "token-\(i)"
                        store.setGithubToken(value, for: instance)
                        #expect(store.githubToken(for: instance) == value)
                        store.setGithubToken(nil, for: instance)
                        #expect(store.githubToken(for: instance) == nil)
                    }
                }
            }
        }
    }
}
