import Foundation
import Testing
@testable import Verdi

@Suite("Review Preset Store Tests")
@MainActor
struct ReviewPresetStoreTests {

    // MARK: - Mock Storage

    final class InMemoryStorage: StorageProvider, @unchecked Sendable {
        var storedData: Data?

        func load() throws -> Data? {
            storedData
        }

        func save(_ data: Data) throws {
            storedData = data
        }
    }

    // MARK: - Helpers

    private func makeStore(
        storage: InMemoryStorage = InMemoryStorage(),
        suiteName: String = "test.presetStore.\(UUID().uuidString)"
    ) -> (ReviewPresetStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = ReviewPresetStore(storage: storage, defaults: defaults)
        return (store, defaults)
    }

    // MARK: - Initialization

    @Test("Init seeds built-in presets when storage is empty")
    func initSeedsBuiltIns() {
        let (store, _) = makeStore()

        #expect(store.presets.count == 5)
        #expect(store.presets.contains { $0.id == BuiltInPresets.defaultID })
        #expect(store.presets.contains { $0.id == BuiltInPresets.thoroughID })
        #expect(store.presets.contains { $0.id == BuiltInPresets.quickID })
        #expect(store.presets.contains { $0.id == BuiltInPresets.securityID })
        #expect(store.presets.contains { $0.id == BuiltInPresets.exhaustiveID })
    }

    @Test("Init updates saved built-ins while preserving personal instructions")
    func initPreservesExisting() throws {
        let storage = InMemoryStorage()

        // Pre-populate storage with a modified default preset
        var modified = BuiltInPresets.defaultPreset
        modified.enabledFocusAreas = [.bugs]
        modified.customInstructions = "My custom note"
        let data = try JSONEncoder().encode([modified])
        storage.storedData = data

        let (store, _) = makeStore(storage: storage)

        #expect(store.presets.count == 5)

        // The new level resets old focus choices, but retains personal instructions.
        let defaultPreset = store.presets.first { $0.id == BuiltInPresets.defaultID }
        #expect(defaultPreset?.enabledFocusAreas == BuiltInPresets.defaultPreset.enabledFocusAreas)
        #expect(defaultPreset?.customInstructions == "My custom note")
    }

    @Test("Init refreshes a renamed built-in while preserving personal instructions")
    func initRefreshesRenamedBuiltIn() throws {
        let storage = InMemoryStorage()
        var previousQuick = BuiltInPresets.quickPreset
        previousQuick.name = "Quick"
        previousQuick.enabledFocusAreas = [.security]
        previousQuick.customInstructions = "Treat auth changes as urgent"
        storage.storedData = try JSONEncoder().encode([previousQuick])

        let (store, _) = makeStore(storage: storage)
        let focused = try #require(store.presets.first { $0.id == BuiltInPresets.quickID })

        #expect(focused.name == "Quick")
        #expect(focused.enabledFocusAreas == BuiltInPresets.quickPreset.enabledFocusAreas)
        #expect(focused.customInstructions == "Treat auth changes as urgent")
    }

    @Test("Built-in configuration levels keep their stable IDs and effort mapping")
    func builtInConfigurationLevels() {
        #expect(BuiltInPresets.quickPreset.name == "Quick")
        #expect(BuiltInPresets.defaultPreset.name == "Balanced")
        #expect(BuiltInPresets.thoroughPreset.name == "Deep")
        #expect(BuiltInPresets.exhaustivePreset.name == "Exhaustive")
        #expect(BuiltInPresets.quickPreset.effort == "low")
        #expect(BuiltInPresets.defaultPreset.effort == "medium")
        #expect(BuiltInPresets.thoroughPreset.effort == "high")
        #expect(BuiltInPresets.quickPreset.id == BuiltInPresets.quickID)
        #expect(BuiltInPresets.defaultPreset.id == BuiltInPresets.defaultID)
        #expect(BuiltInPresets.thoroughPreset.id == BuiltInPresets.thoroughID)
    }

    @Test("Default selected preset ID is Default")
    func defaultSelectedPreset() {
        let (store, _) = makeStore()
        #expect(store.selectedPresetId == BuiltInPresets.defaultID)
    }

    // MARK: - Selected Preset

    @Test("Selected preset persists in UserDefaults")
    func selectedPresetPersists() {
        let suiteName = "test.presetStore.persist.\(UUID().uuidString)"
        let storage = InMemoryStorage()

        let (store1, _) = makeStore(storage: storage, suiteName: suiteName)
        store1.selectedPresetId = BuiltInPresets.thoroughID

        let defaults = UserDefaults(suiteName: suiteName)!
        let store2 = ReviewPresetStore(storage: storage, defaults: defaults)
        #expect(store2.selectedPresetId == BuiltInPresets.thoroughID)
    }

    @Test("Selected preset falls back to Default when ID not found")
    func selectedPresetFallback() {
        let (store, _) = makeStore()
        store.selectedPresetId = UUID() // nonexistent

        #expect(store.selectedPreset.id == BuiltInPresets.defaultID)
    }

    // MARK: - CRUD Operations

    @Test("Add custom preset")
    func addPreset() {
        let (store, _) = makeStore()

        let custom = ReviewPreset(
            id: UUID(),
            name: "Custom",
            description: "My preset",
            isBuiltIn: false,
            basePromptTemplate: "Review {url}",
            enabledFocusAreas: [.bugs],
            customInstructions: "",
            createdAt: Date(),
            updatedAt: Date()
        )

        store.addPreset(custom)

        #expect(store.presets.count == 6)
        #expect(store.presets.contains { $0.id == custom.id })
    }

    @Test("Update custom preset changes all fields")
    func updateCustomPreset() {
        let (store, _) = makeStore()

        var custom = ReviewPreset(
            id: UUID(),
            name: "Custom",
            description: "Original",
            isBuiltIn: false,
            basePromptTemplate: "Original template",
            enabledFocusAreas: [.bugs],
            customInstructions: "",
            createdAt: Date(),
            updatedAt: Date()
        )
        store.addPreset(custom)

        custom.name = "Updated"
        custom.basePromptTemplate = "New template"
        custom.enabledFocusAreas = [.security, .performance]
        store.updatePreset(custom)

        let updated = store.presets.first { $0.id == custom.id }
        #expect(updated?.name == "Updated")
        #expect(updated?.basePromptTemplate == "New template")
        #expect(updated?.enabledFocusAreas == [.security, .performance])
    }

    @Test("Update built-in preset only changes focus areas and custom instructions")
    func updateBuiltInPresetLimited() {
        let (store, _) = makeStore()

        var preset = store.presets.first { $0.id == BuiltInPresets.defaultID }!
        let originalTemplate = preset.basePromptTemplate

        preset.basePromptTemplate = "Hacked template"
        preset.enabledFocusAreas = [.documentation]
        preset.customInstructions = "Extra instructions"
        store.updatePreset(preset)

        let updated = store.presets.first { $0.id == BuiltInPresets.defaultID }!
        #expect(updated.basePromptTemplate == originalTemplate, "Template should not be changed for built-in")
        #expect(updated.enabledFocusAreas == [.documentation])
        #expect(updated.customInstructions == "Extra instructions")
    }

    @Test("Delete custom preset removes it")
    func deleteCustomPreset() {
        let (store, _) = makeStore()

        let custom = ReviewPreset(
            id: UUID(),
            name: "ToDelete",
            description: "Will be deleted",
            isBuiltIn: false,
            basePromptTemplate: "template",
            enabledFocusAreas: [.bugs],
            customInstructions: "",
            createdAt: Date(),
            updatedAt: Date()
        )
        store.addPreset(custom)
        #expect(store.presets.count == 6)

        let deleted = store.deletePreset(id: custom.id)
        #expect(deleted)
        #expect(store.presets.count == 5)
    }

    @Test("Delete built-in preset is refused")
    func deleteBuiltInRefused() {
        let (store, _) = makeStore()

        let deleted = store.deletePreset(id: BuiltInPresets.defaultID)
        #expect(!deleted)
        #expect(store.presets.count == 5)
    }

    @Test("Delete selected preset resets selection to Default")
    func deleteSelectedResetsToDefault() {
        let (store, _) = makeStore()

        let custom = ReviewPreset(
            id: UUID(),
            name: "Selected",
            description: "",
            isBuiltIn: false,
            basePromptTemplate: "template",
            enabledFocusAreas: [.bugs],
            customInstructions: "",
            createdAt: Date(),
            updatedAt: Date()
        )
        store.addPreset(custom)
        store.selectedPresetId = custom.id

        store.deletePreset(id: custom.id)
        #expect(store.selectedPresetId == BuiltInPresets.defaultID)
    }

    @Test("Duplicate preset creates copy with new ID")
    func duplicatePreset() {
        let (store, _) = makeStore()

        let copy = store.duplicatePreset(id: BuiltInPresets.defaultID, name: "Default Copy")
        #expect(copy != nil)
        #expect(copy?.id != BuiltInPresets.defaultID)
        #expect(copy?.name == "Default Copy")
        #expect(copy?.isBuiltIn == false)
        #expect(copy?.enabledFocusAreas == BuiltInPresets.defaultPreset.enabledFocusAreas)
        #expect(store.presets.count == 6)
    }

    // MARK: - Reset Built-in

    @Test("Reset built-in preset restores original values")
    func resetBuiltInPreset() {
        let (store, _) = makeStore()

        // Modify the default preset
        var preset = store.presets.first { $0.id == BuiltInPresets.defaultID }!
        preset.enabledFocusAreas = [.documentation]
        preset.customInstructions = "Custom note"
        store.updatePreset(preset)

        // Verify modification
        let modified = store.presets.first { $0.id == BuiltInPresets.defaultID }!
        #expect(modified.enabledFocusAreas == [.documentation])

        // Reset
        store.resetBuiltInPreset(id: BuiltInPresets.defaultID)

        let reset = store.presets.first { $0.id == BuiltInPresets.defaultID }!
        #expect(reset.enabledFocusAreas == BuiltInPresets.defaultPreset.enabledFocusAreas)
        #expect(reset.customInstructions.isEmpty)
    }

    // MARK: - Sorting

    @Test("Sorted presets: built-in first, then custom by createdAt")
    func sortedPresets() {
        let (store, _) = makeStore()

        let custom1 = ReviewPreset(
            id: UUID(), name: "Newer", description: "", isBuiltIn: false,
            basePromptTemplate: "", enabledFocusAreas: [],
            customInstructions: "",
            createdAt: Date(timeIntervalSinceNow: 100),
            updatedAt: Date()
        )
        let custom2 = ReviewPreset(
            id: UUID(), name: "Older", description: "", isBuiltIn: false,
            basePromptTemplate: "", enabledFocusAreas: [],
            customInstructions: "",
            createdAt: Date(timeIntervalSinceNow: 50),
            updatedAt: Date()
        )
        store.addPreset(custom1)
        store.addPreset(custom2)

        let sorted = store.sortedPresets
        // First five are built-in, then custom sorted by createdAt
        #expect(sorted.count == 7)
        #expect(sorted[0].id == BuiltInPresets.quickID)
        #expect(sorted[1].id == BuiltInPresets.defaultID)
        #expect(sorted[2].id == BuiltInPresets.thoroughID)
        #expect(sorted[3].id == BuiltInPresets.exhaustiveID)
        #expect(sorted[4].id == BuiltInPresets.securityID)
        #expect(sorted[5].name == "Older")
        #expect(sorted[6].name == "Newer")
    }

    // MARK: - Persistence Roundtrip

    @Test("Presets survive save and reload")
    func persistenceRoundtrip() {
        let storage = InMemoryStorage()
        let suiteName = "test.presetStore.roundtrip.\(UUID().uuidString)"

        let (store1, _) = makeStore(storage: storage, suiteName: suiteName)

        let custom = ReviewPreset(
            id: UUID(), name: "Persisted", description: "Survives reload",
            isBuiltIn: false, basePromptTemplate: "template",
            enabledFocusAreas: [.bugs, .testing],
            customInstructions: "Keep this",
            createdAt: Date(), updatedAt: Date()
        )
        store1.addPreset(custom)

        // Create new store from same storage
        let defaults2 = UserDefaults(suiteName: suiteName)!
        let store2 = ReviewPresetStore(storage: storage, defaults: defaults2)

        #expect(store2.presets.count == 6)
        let loaded = store2.presets.first { $0.id == custom.id }
        #expect(loaded?.name == "Persisted")
        #expect(loaded?.enabledFocusAreas == [.bugs, .testing])
        #expect(loaded?.customInstructions == "Keep this")
    }
    // MARK: - Which preset a review runs under

    /// The chain that decides which preset a review uses: the choice made when starting it, then
    /// the repository's default, then the one selected in Settings. Each step also has to survive
    /// naming a preset that has since been deleted, which is otherwise a crash or a wrong review.

    @Test("A preset chosen for the review wins")
    func chosenPresetWins() {
        let (store, _) = makeStore()
        let chosen = store.presets[1]
        store.selectedPresetId = store.presets[0].id
        RepositoryOverrideIndex.update(from: [])
        #expect(store.preset(chosen: chosen.id, repoPath: "acme/app").id == chosen.id)
    }

    @Test("Without a choice the repository's default is used")
    func repositoryDefaultIsUsed() {
        let (store, _) = makeStore()
        let repositoryPreset = store.presets[1]
        store.selectedPresetId = store.presets[0].id
        RepositoryOverrideIndex.update(from: [
            ConfiguredRepository(displayName: "App", owner: "acme", repoName: "app", defaultPresetId: repositoryPreset.id)
        ])
        #expect(store.preset(chosen: nil, repoPath: "acme/app").id == repositoryPreset.id)
    }

    @Test("A review's choice outranks the repository's default")
    func choiceOutranksTheRepository() {
        let (store, _) = makeStore()
        let chosen = store.presets[0]
        let repositoryPreset = store.presets[1]
        RepositoryOverrideIndex.update(from: [
            ConfiguredRepository(displayName: "App", owner: "acme", repoName: "app", defaultPresetId: repositoryPreset.id)
        ])
        #expect(store.preset(chosen: chosen.id, repoPath: "acme/app").id == chosen.id)
    }

    @Test("With neither, the preset selected in Settings is used")
    func selectedPresetIsTheFallback() {
        let (store, _) = makeStore()
        let selected = store.presets[1]
        store.selectedPresetId = selected.id
        RepositoryOverrideIndex.update(from: [])
        #expect(store.preset(chosen: nil, repoPath: "acme/app").id == selected.id)
        #expect(store.preset(chosen: nil, repoPath: nil).id == selected.id)
    }

    @Test("A deleted preset named for the review falls through instead of failing")
    func deletedChoiceFallsThrough() {
        let (store, _) = makeStore()
        let selected = store.presets[0]
        store.selectedPresetId = selected.id
        RepositoryOverrideIndex.update(from: [])
        #expect(store.preset(chosen: UUID(), repoPath: "acme/app").id == selected.id)
    }

    @Test("A repository pointing at a deleted preset falls through to the selected one")
    func deletedRepositoryDefaultFallsThrough() {
        let (store, _) = makeStore()
        let selected = store.presets[0]
        store.selectedPresetId = selected.id
        RepositoryOverrideIndex.update(from: [
            ConfiguredRepository(displayName: "App", owner: "acme", repoName: "app", defaultPresetId: UUID())
        ])
        #expect(store.preset(chosen: nil, repoPath: "acme/app").id == selected.id)
    }

    @Test("Another repository's default does not leak into this one")
    func defaultsDoNotLeakBetweenRepositories() {
        let (store, _) = makeStore()
        let selected = store.presets[0]
        let otherPreset = store.presets[1]
        store.selectedPresetId = selected.id
        RepositoryOverrideIndex.update(from: [
            ConfiguredRepository(displayName: "Other", owner: "acme", repoName: "other", defaultPresetId: otherPreset.id)
        ])
        #expect(store.preset(chosen: nil, repoPath: "acme/app").id == selected.id)
        #expect(store.preset(chosen: nil, repoPath: "acme/other").id == otherPreset.id)
    }

}
