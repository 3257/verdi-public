import Foundation

/// Store for managing review presets with persistence
@MainActor
@Observable
final class ReviewPresetStore {
    static let shared = ReviewPresetStore()

    private static let defaultSubdirectory = "Verdi"
    private static let defaultFilename = "reviewPresets.json"
    /// Envelope version of reviewPresets.json
    static let schemaVersion: StorageSchema.Version = 1

    private enum Keys {
        static let selectedPresetId = "prReview.preset.selectedId"
        static let builtInDefaultsVersion = "prReview.preset.builtInDefaultsVersion"
    }
    /// Version 2 replaces the old Low/Balanced/High plans with explicit provider-aware levels.
    private static let builtInDefaultsVersion = 2

    private let storage: StorageProvider
    /// The saved file exists but could not be decoded; saving is refused so it is never replaced
    private(set) var readFailed = false
    /// Changes in this session that are not on disk
    private(set) var hasUnsavedChanges = false
    private let defaults: UserDefaults
    private(set) var presets: [ReviewPreset] = []

    /// The ID of the currently selected preset
    var selectedPresetId: UUID {
        didSet { defaults.set(selectedPresetId.uuidString, forKey: Keys.selectedPresetId) }
    }

    /// The currently selected preset, falling back to Default
    var selectedPreset: ReviewPreset {
        presets.first { $0.id == selectedPresetId } ?? BuiltInPresets.defaultPreset
    }

    /// The preset a review runs under, narrowest choice first: the one picked when starting it,
    /// then the repository's default, then the one selected in Settings. A named preset that no
    /// longer exists falls through rather than failing the review.
    func preset(chosen chosenId: UUID?, repoPath: String?) -> ReviewPreset {
        if let chosenId, let preset = presets.first(where: { $0.id == chosenId }) { return preset }
        if let repositoryId = RepositoryOverrideIndex.defaultPresetId(forRepoPath: repoPath),
           let preset = presets.first(where: { $0.id == repositoryId }) { return preset }
        return selectedPreset
    }

    /// Presets sorted: built-in first, then custom by createdAt
    var sortedPresets: [ReviewPreset] {
        let builtIn = presets.filter(\.isBuiltIn).sorted { lhs, rhs in
            let order = BuiltInPresets.all.map(\.id)
            let lhsIndex = order.firstIndex(of: lhs.id) ?? Int.max
            let rhsIndex = order.firstIndex(of: rhs.id) ?? Int.max
            return lhsIndex < rhsIndex
        }
        let custom = presets.filter { !$0.isBuiltIn }.sorted { $0.createdAt < $1.createdAt }
        return builtIn + custom
    }

    // MARK: - Initialization

    /// Initialize with default Application Support storage
    convenience init() {
        let storage = fixtureAwareStorage(
            subdirectory: Self.defaultSubdirectory,
            filename: Self.defaultFilename
        )
        self.init(storage: storage)
    }

    /// Initialize with custom storage and defaults (for testing)
    init(storage: StorageProvider, defaults: UserDefaults = .standard) {
        self.storage = storage
        self.defaults = defaults

        // Load selected preset ID
        if let savedId = defaults.string(forKey: Keys.selectedPresetId),
           let uuid = UUID(uuidString: savedId) {
            self.selectedPresetId = uuid
        } else {
            self.selectedPresetId = BuiltInPresets.defaultID
        }

        load()
        ensureBuiltInPresetsExist()
    }

    // MARK: - CRUD

    /// Add a new custom preset
    func addPreset(_ preset: ReviewPreset) {
        presets.append(preset)
        save()
    }

    /// Update an existing preset
    /// Built-in presets allow plan, focus and provider-model tuning while retaining their name
    /// and effort level.
    func updatePreset(_ preset: ReviewPreset) {
        guard let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }

        if presets[index].isBuiltIn {
            // Keep a built-in's identity and effort level stable; its plan and focus are tunable.
            presets[index].enabledFocusAreas = preset.enabledFocusAreas
            presets[index].customInstructions = preset.customInstructions
            presets[index].reviewStrategy = preset.reviewStrategy
            presets[index].tierThresholds = preset.tierThresholds
            presets[index].agentModels = preset.agentModels
            presets[index].singlePassModel = preset.singlePassModel
            presets[index].providerAgentModels = preset.providerAgentModels
            presets[index].providerSinglePassModels = preset.providerSinglePassModels
            presets[index].updatedAt = Date()
        } else {
            presets[index] = preset
        }
        save()
    }

    /// Delete a preset (refuses to delete built-in presets)
    /// Returns true if the preset was deleted
    @discardableResult
    func deletePreset(id: UUID) -> Bool {
        guard let index = presets.firstIndex(where: { $0.id == id }),
              !presets[index].isBuiltIn else {
            return false
        }

        presets.remove(at: index)

        // Reset selection if deleted preset was selected
        if selectedPresetId == id {
            selectedPresetId = BuiltInPresets.defaultID
        }

        save()
        return true
    }

    /// Duplicate a preset with a new name
    func duplicatePreset(id: UUID, name: String) -> ReviewPreset? {
        guard let source = presets.first(where: { $0.id == id }) else { return nil }
        let copy = source.duplicate(name: name)
        presets.append(copy)
        save()
        return copy
    }

    /// Reset a built-in preset to its original focus areas and clear custom instructions
    func resetBuiltInPreset(id: UUID) {
        guard let index = presets.firstIndex(where: { $0.id == id }),
              presets[index].isBuiltIn,
              let original = BuiltInPresets.all.first(where: { $0.id == id }) else {
            return
        }

        presets[index].enabledFocusAreas = original.enabledFocusAreas
        presets[index].customInstructions = ""
        presets[index].basePromptTemplate = original.basePromptTemplate
        presets[index].reviewStrategy = original.reviewStrategy
        presets[index].effort = original.effort
        presets[index].tierThresholds = original.tierThresholds
        presets[index].agentModels = original.agentModels
        presets[index].singlePassModel = original.singlePassModel
        presets[index].providerAgentModels = original.providerAgentModels
        presets[index].providerSinglePassModels = original.providerSinglePassModels
        presets[index].updatedAt = Date()
        save()
    }

    // MARK: - Persistence

    private func load() {
        do {
            guard let data = try storage.load() else {
                presets = []
                readFailed = false
                return
            }
            presets = try StorageSchema.decode([ReviewPreset].self, from: data, version: Self.schemaVersion)
            readFailed = false
        } catch {
            Logger.error("ReviewPresetStore", "Failed to load presets", error: error)
            storage.preserveUnreadableData()
            presets = []
            readFailed = true
        }
    }

    private func save() {
        // A file this version cannot read (corrupt, or written by a newer Verdi) stays untouched;
        // the built-ins and any edits live in memory until a reload reads it.
        guard !readFailed else {
            hasUnsavedChanges = true
            Logger.warning("ReviewPresetStore", "Not saving presets: the saved file could not be read")
            return
        }
        do {
            let data = try StorageSchema.encode(presets, version: Self.schemaVersion)
            try storage.save(data)
            hasUnsavedChanges = false
        } catch {
            hasUnsavedChanges = true
            Logger.error("ReviewPresetStore", "Failed to save presets", error: error)
        }
    }

    /// Reload from disk
    func reload() {
        load()
        ensureBuiltInPresetsExist()
    }

    // MARK: - Built-in Preset Management

    /// Ensure all built-in presets exist, preserving user edits to focus areas/custom instructions
    private func ensureBuiltInPresetsExist() {
        var changed = false
        let needsNewDefaults = defaults.integer(forKey: Keys.builtInDefaultsVersion) < Self.builtInDefaultsVersion

        for builtIn in BuiltInPresets.all {
            if let index = presets.firstIndex(where: { $0.id == builtIn.id }) {
                if needsNewDefaults {
                    // Apply the new named levels once to existing installs. Preserve personal
                    // instructions and threshold tuning; custom configurations are untouched.
                    var updated = builtIn
                    updated.customInstructions = presets[index].customInstructions
                    updated.tierThresholds = presets[index].tierThresholds ?? builtIn.tierThresholds
                    updated.updatedAt = Date()
                    presets[index] = updated
                    changed = true
                    continue
                }
                // Built-ins have stable identities. Refresh presentation/template fields when the
                // app changes them (for example, Quick became Focused), while preserving the
                // fields the UI explicitly lets a person customise.
                if presets[index].name != builtIn.name
                    || presets[index].description != builtIn.description
                    || presets[index].basePromptTemplate != builtIn.basePromptTemplate {
                    presets[index].name = builtIn.name
                    presets[index].description = builtIn.description
                    presets[index].basePromptTemplate = builtIn.basePromptTemplate
                    changed = true
                }
                if presets[index].effort == nil, let effort = builtIn.effort {
                    presets[index].effort = effort
                    changed = true
                }
                continue
            }
            presets.append(builtIn)
            changed = true
        }

        // The previous settings stored all size thresholds and budgets globally. Copy those
        // exact values into each legacy configuration once, preserving their behavior while
        // making future edits belong to the selected configuration.
        for index in presets.indices where presets[index].tierThresholds == nil {
            presets[index].tierThresholds = ReviewTierSettings.thresholds
            changed = true
        }

        if changed {
            save()
        }
        if needsNewDefaults, !readFailed {
            defaults.set(Self.builtInDefaultsVersion, forKey: Keys.builtInDefaultsVersion)
        }
    }
}
