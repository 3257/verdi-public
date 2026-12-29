import SwiftUI

/// Settings section for configuring review presets with focus areas and custom instructions
struct ReviewPresetSettingsSection: View {
    @State private var presetStore = ReviewPresetStore.shared
    @State private var providerManager = PRReviewProviderManager.shared
    @State private var showNewPresetSheet = false
    @State private var presetPendingDeletion: ReviewPreset?
    @State private var showAdvancedPrompt = false
    @State private var isAdvancedConfigurationExpanded = false
    /// Saves a typed model ID into the preset row whose picker asked for one
    @State private var typedModelIDTarget: ((String) -> Void)?
    @State private var customInstructionsText = ""
    @State private var instructionsPresetID: UUID?
    @State private var debounceTask: Task<Void, Never>?

    private let focusAreaColumns = [
        GridItem(.flexible()),
        GridItem(.flexible())
    ]
    private var provider: PRReviewProviderType { providerManager.selectedProviderType }

    var body: some View {
        let presetID = presetStore.selectedPresetId
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                presetPicker
                presetDescription
                configurationLevelPicker
                Button {
                    isAdvancedConfigurationExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(isAdvancedConfigurationExpanded ? 90 : 0))
                            .foregroundStyle(.secondary)
                        SettingsSearchableText("Advanced configuration")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Advanced configuration")
                .accessibilityValue(isAdvancedConfigurationExpanded ? "1" : "0")
                .accessibilityIdentifier("preset-advanced-configuration")
                if isAdvancedConfigurationExpanded {
                    VStack(alignment: .leading, spacing: 12) {
                        strategyPicker
                        customInstructionsEditor
                        if !presetStore.selectedPreset.isBuiltIn && PRReviewProviderRegistry.make(type: provider).capabilities.contains(.effortSelection) {
                            effortPicker
                        }
                        MultiAgentSettingsSection(thresholds: Binding(
                            get: { (presetStore.presets.first { $0.id == presetID } ?? presetStore.selectedPreset).resolvedTierThresholds },
                            set: { value in
                                guard var preset = presetStore.presets.first(where: { $0.id == presetID }) else { return }
                                preset.tierThresholds = value
                                presetStore.updatePreset(preset)
                            }
                        ))
                        .id(presetID)
                        // The configuration's own models first; the app defaults only fill
                        // what it leaves open, so they come second
                        if provider != .custom {
                            modelPickers
                        }
                        ReviewModelSettingsSection()
                        ReviewCustomModelsSection()
                        focusAreaGrid
                        advancedPromptPreview
                    }
                    .padding(.top, 8)
                }
                if presetStore.selectedPreset.isBuiltIn {
                    SettingsButton("Reset to Default") {
                        debounceTask?.cancel()
                        presetStore.resetBuiltInPreset(id: presetStore.selectedPresetId)
                        syncCustomInstructionsText()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        } header: {
            SettingsLabel("Review Configuration", systemImage: "slider.horizontal.3")
        } footer: {
            SettingsSearchableText("Quick, Balanced, Deep and Exhaustive have fixed agent plans and separate Claude/Codex models. Security is a specialist choice. Advanced configuration contains strategy, budgets, provider models and review focus.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .onDisappear { flushCustomInstructions(for: instructionsPresetID ?? presetID) }
    }

    // MARK: - Preset Picker

    private var presetPicker: some View {
        HStack {
            SettingsPicker("Preset", selection: $presetStore.selectedPresetId) {
                ForEach(presetStore.sortedPresets) { preset in
                    SettingsSearchableText(preset.name).tag(preset.id)
                }
            }
            .pickerStyle(.menu)

            SettingsButton("Duplicate") {
                duplicateSelectedPreset()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if !presetStore.selectedPreset.isBuiltIn {
                SettingsButton("Delete", systemImage: "trash", role: .destructive) {
                    presetPendingDeletion = presetStore.selectedPreset
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("delete-review-configuration")
            }

            Button {
                showNewPresetSheet = true
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .onChange(of: presetStore.selectedPresetId) { oldID, _ in
            flushCustomInstructions(for: oldID)
            syncCustomInstructionsText()
        }
        .onAppear {
            syncCustomInstructionsText()
        }
        .sheet(isPresented: $showNewPresetSheet) {
            NewPresetSheet(presetStore: presetStore)
        }
        .confirmationDialog(
            "Delete \(presetPendingDeletion?.name ?? "")?",
            isPresented: Binding(
                get: { presetPendingDeletion != nil },
                set: { if !$0 { presetPendingDeletion = nil } }
            )
        ) {
            if let presetPendingDeletion {
                SettingsButton("Delete \(presetPendingDeletion.name)", role: .destructive) {
                    debounceTask?.cancel()
                    presetStore.deletePreset(id: presetPendingDeletion.id)
                    self.presetPendingDeletion = nil
                    syncCustomInstructionsText()
                }
            }
        } message: {
            SettingsSearchableText("This removes the custom review configuration.")
        }
    }

    // MARK: - Description

    private var presetDescription: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText(presetStore.selectedPreset.description)
            SettingsSearchableText(effectiveConfigurationSummary)
        }
        .font(AppTypography.font(.caption))
        .foregroundStyle(.secondary)
    }

    private var effectiveConfigurationSummary: String {
        let preset = presetStore.selectedPreset
        let plan = ReviewTiering.plan(
            strategy: preset.reviewStrategy,
            lines: nil,
            files: 0,
            enabledAreas: preset.enabledFocusAreas,
            thresholds: preset.resolvedTierThresholds,
            model: { preset.model(for: $0, provider: provider) }
        )
        let models = plan.groups.count > 1
            ? plan.groups.map { ReviewModelSettings.label(for: $0.model, provider: provider) }.joined(separator: " · ")
            : ReviewModelSettings.label(for: preset.resolvedSinglePassModel(for: provider), provider: provider)
        let effort = preset.effort.map(ReviewEffortSettings.label(for:)) ?? "by PR size"
        return "\(provider.displayName) · \(plan.agentCount) agent\(plan.agentCount == 1 ? "" : "s") · \(models) · \(effort) effort"
    }

    // MARK: - Effort and Models

    private var configurationLevelPicker: some View {
        SettingsPicker("Configuration", selection: Binding(
            get: { presetStore.selectedPreset.id },
            set: { presetStore.selectedPresetId = $0 }
        )) {
            ForEach([BuiltInPresets.quickID, BuiltInPresets.defaultID, BuiltInPresets.deepID, BuiltInPresets.exhaustiveID], id: \.self) { id in
                if let preset = presetStore.presets.first(where: { $0.id == id }) {
                    SettingsSearchableText(preset.name).tag(id)
                }
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("review-configuration-level")
    }

    /// The preset's effort, which every review under it uses unless the repository or the person
    /// starting the review says otherwise.
    private var effortPicker: some View {
        let presetID = presetStore.selectedPresetId
        return SettingsEffortControl(title: "Effort", value: Binding(
            get: { presetStore.presets.first { $0.id == presetID }?.effort },
            set: { value in
                guard var preset = presetStore.presets.first(where: { $0.id == presetID }) else { return }
                preset.effort = value
                presetStore.updatePreset(preset)
            }
        ), inheritedLabel: "Review-plan default", identifier: "preset-effort")
        .id(presetID)
    }

    /// Models this preset uses, one row per enabled focus area plus the single agent. Each row
    /// left on the app default keeps it, so a preset can raise the reasoning areas without
    /// dragging the cheap ones up with them.
    private var modelPickers: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSearchableText("\(presetStore.selectedPreset.name) models · \(provider.displayName)")
                .font(AppTypography.font(.subheadline))
                .bold()
                .frame(maxWidth: .infinity, alignment: .leading)
            // swiftlint:disable:next line_length
            SettingsSearchableText("Reviews with \(presetStore.selectedPreset.name) on \(provider.displayName) use these models. A model chosen here wins over the App Default Models below; only rows set to \"App default\" use them.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            modelRow(
                label: "Single agent",
                selection: Binding(
                    get: { presetSinglePassModel ?? Self.appDefaultTag },
                    set: { value in
                        var preset = presetStore.selectedPreset
                        setPresetSinglePassModel(value == Self.appDefaultTag ? nil : value, on: &preset)
                        presetStore.updatePreset(preset)
                    }
                ),
                appDefault: ReviewModelSettings.label(for: ReviewModelSettings.singlePassModel(for: provider), provider: provider),
                identifier: "preset-model-single-pass"
            )

            ForEach(ReviewFocusArea.allCases.filter { presetStore.selectedPreset.enabledFocusAreas.contains($0) }) { area in
                modelRow(
                    label: area.displayName,
                    selection: Binding(
                        get: { presetAgentModels[area] ?? Self.appDefaultTag },
                        set: { value in
                            var preset = presetStore.selectedPreset
                            setPresetAgentModel(value == Self.appDefaultTag ? nil : value, for: area, on: &preset)
                            presetStore.updatePreset(preset)
                        }
                    ),
                    appDefault: ReviewModelSettings.label(for: ReviewModelSettings.model(for: area, provider: provider), provider: provider),
                    identifier: "preset-model-\(area.rawValue)"
                )
            }
        }
        .reviewModelIDEntry(
            isPresented: Binding(
                get: { typedModelIDTarget != nil },
                set: { if !$0 { typedModelIDTarget = nil } }
            ),
            provider: provider
        ) { id in typedModelIDTarget?(id) }
    }

    private func modelRow(label: String, selection: Binding<String>, appDefault: String, identifier: String) -> some View {
        HStack {
            SettingsSearchableText(label)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            Spacer()
            SettingsPicker("", selection: Binding(
                get: { selection.wrappedValue },
                set: { value in
                    if value == ReviewModelIDEntry.tag {
                        typedModelIDTarget = { selection.wrappedValue = $0 }
                    } else {
                        selection.wrappedValue = value
                    }
                }
            )) {
                SettingsSearchableText("App default (\(appDefault))").tag(Self.appDefaultTag)
                ForEach(
                    ReviewModelSettings.choices(
                        for: provider,
                        including: selection.wrappedValue == Self.appDefaultTag ? nil : selection.wrappedValue
                    ),
                    id: \.id
                ) { choice in
                    SettingsSearchableText(choice.label).tag(choice.id)
                }
                if provider != .custom {
                    Divider()
                    SettingsSearchableText(ReviewModelIDEntry.menuLabel).tag(ReviewModelIDEntry.tag)
                }
            }
            .frame(width: 300)
            .accessibilityIdentifier(identifier)
        }
    }

    /// Tags for "no choice", kept distinct from the empty id that means "send no flag".
    private static let tierTableTag = "perTier"
    private static let appDefaultTag = "appDefault"

    private var presetAgentModels: [ReviewFocusArea: String] {
        provider == .claudeCode
            ? presetStore.selectedPreset.agentModels.reduce(into: [:]) { result, item in
                if let area = ReviewFocusArea(rawValue: item.key) { result[area] = item.value }
            }
            : presetStore.selectedPreset.providerAgentModels.models(for: provider)
    }

    private var presetSinglePassModel: String? {
        presetStore.selectedPreset.ownSinglePassModel(for: provider)
    }

    private func setPresetAgentModel(_ model: String?, for area: ReviewFocusArea, on preset: inout ReviewPreset) {
        if provider == .claudeCode {
            preset.agentModels[area.rawValue] = model
        } else {
            preset.providerAgentModels[provider, area] = model
        }
    }

    private func setPresetSinglePassModel(_ model: String?, on preset: inout ReviewPreset) {
        if provider == .claudeCode {
            preset.singlePassModel = model
        } else {
            preset.providerSinglePassModels[provider.rawValue] = model
        }
    }

    // MARK: - Strategy Picker

    private var strategyPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SettingsSearchableText("Review Strategy")
                    .font(AppTypography.font(.subheadline))
                    .bold()
                Spacer()
                SettingsPicker("", selection: Binding(
                    get: { presetStore.selectedPreset.reviewStrategy },
                    set: { newStrategy in
                        var preset = presetStore.selectedPreset
                        preset.reviewStrategy = newStrategy
                        presetStore.updatePreset(preset)
                    }
                )) {
                    ForEach(ReviewStrategy.allCases) { strategy in
                        SettingsSearchableText(strategy.displayName).tag(strategy)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
            }

            SettingsSearchableText(presetStore.selectedPreset.reviewStrategy.description)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Focus Area Grid

    private var focusAreaGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSearchableText("Focus Areas")
                .font(AppTypography.font(.subheadline))
                .bold()

            LazyVGrid(columns: focusAreaColumns, alignment: .leading, spacing: 8) {
                ForEach(ReviewFocusArea.allCases) { area in
                    FocusAreaToggle(
                        area: area,
                        isEnabled: presetStore.selectedPreset.enabledFocusAreas.contains(area)
                    ) { enabled in
                        toggleFocusArea(area, enabled: enabled)
                    }
                }
            }
        }
    }

    // MARK: - Custom Instructions

    private var customInstructionsEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Custom Instructions")
                .font(AppTypography.font(.subheadline))
                .bold()

            TextEditor(text: $customInstructionsText)
                .accessibilityIdentifier("preset-custom-instructions")
                .font(AppTypography.font(.body, design: .monospaced))
                .frame(minHeight: 60, maxHeight: 120)
                .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )
                .onChange(of: customInstructionsText) { _, newValue in
                    debounceSaveCustomInstructions(newValue)
                }

            SettingsSearchableText("Project-specific context or additional review instructions")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Advanced Prompt Preview

    private var advancedPromptPreview: some View {
        DisclosureGroup("View Assembled Prompt", isExpanded: $showAdvancedPrompt) {
            ScrollView {
                SettingsSearchableText(assembledPromptPreview)
                    .font(AppTypography.font(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 200)
            .padding(8)
            .background(Color.appEditorBackground)
            .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        }
        .font(AppTypography.font(.subheadline))
    }

    // MARK: - Helpers

    private var assembledPromptPreview: String {
        let previewURL = URL(string: "https://github.com/owner/repo/pull/123")!
        return PRReviewPromptBuilder.buildPrompt(
            prURL: previewURL,
            preset: presetStore.selectedPreset
        )
    }

    private func syncCustomInstructionsText() {
        instructionsPresetID = presetStore.selectedPresetId
        customInstructionsText = presetStore.selectedPreset.customInstructions
    }

    private func toggleFocusArea(_ area: ReviewFocusArea, enabled: Bool) {
        var preset = presetStore.selectedPreset
        if enabled {
            preset.enabledFocusAreas.insert(area)
        } else {
            preset.enabledFocusAreas.remove(area)
        }
        presetStore.updatePreset(preset)
    }

    private func flushCustomInstructions(for presetID: UUID) {
        debounceTask?.cancel()
        guard instructionsPresetID == presetID else { return }
        guard var preset = presetStore.presets.first(where: { $0.id == presetID }),
              preset.customInstructions != customInstructionsText else { return }
        preset.customInstructions = customInstructionsText
        presetStore.updatePreset(preset)
    }

    private func debounceSaveCustomInstructions(_ text: String) {
        debounceTask?.cancel()
        let presetID = presetStore.selectedPresetId
        debounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, presetStore.selectedPresetId == presetID else { return }
            guard var preset = presetStore.presets.first(where: { $0.id == presetID }),
                  preset.customInstructions != text else { return }
            preset.customInstructions = text
            presetStore.updatePreset(preset)
        }
    }

    private func duplicateSelectedPreset() {
        flushCustomInstructions(for: presetStore.selectedPresetId)
        let source = presetStore.selectedPreset
        if let copy = presetStore.duplicatePreset(id: source.id, name: "\(source.name) Copy") {
            presetStore.selectedPresetId = copy.id
            syncCustomInstructionsText()
        }
    }
}

// MARK: - Focus Area Toggle

private struct FocusAreaToggle: View {
    let area: ReviewFocusArea
    let isEnabled: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(
            get: { isEnabled },
            set: { onToggle($0) }
        )) {
            SettingsLabel(area.displayName, systemImage: area.icon)
                .font(AppTypography.font(.callout))
        }
        .toggleStyle(.checkbox)
    }
}

// MARK: - New Preset Sheet

private struct NewPresetSheet: View {
    let presetStore: ReviewPresetStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var description = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSearchableText("New Review Preset")
                .font(AppTypography.font(.headline))

            SettingsTextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)

            SettingsTextField("Description", text: $description)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                SettingsButton("Cancel") { dismiss() }
                    .buttonStyle(.bordered)
                SettingsButton("Create") {
                    createPreset()
                }
                .buttonStyle(.consistentPrimary)
                .disabled(name.isEmpty)
            }
        }
        .padding()
        .frame(width: 400)
    }

    private func createPreset() {
        let preset = ReviewPreset(
            id: UUID(),
            name: name,
            description: description,
            isBuiltIn: false,
            basePromptTemplate: BuiltInPresets.defaultPreset.basePromptTemplate,
            enabledFocusAreas: [.bugs, .security],
            customInstructions: "",
            tierThresholds: presetStore.selectedPreset.resolvedTierThresholds,
            createdAt: Date(),
            updatedAt: Date()
        )
        presetStore.addPreset(preset)
        presetStore.selectedPresetId = preset.id
        dismiss()
    }
}
