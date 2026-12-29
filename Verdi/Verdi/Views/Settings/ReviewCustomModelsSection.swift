import SwiftUI

/// Model IDs the CLI accepts that Verdi's catalog lacks, and rewrites from one ID to another
struct ReviewCustomModelsSection: View {
    @State private var providerManager = PRReviewProviderManager.shared
    @State private var customModels: [CustomModelID] = []
    @State private var mappings: [ModelIDMapping] = []
    @State private var newID = ""
    @State private var newLabel = ""
    @State private var newFrom = ""
    @State private var newTo = ""
    @State private var rates: [CodexCostRate] = []
    @State private var newRateModel = ""
    @State private var newRateInput = ""
    @State private var newRateCachedInput = ""
    @State private var newRateOutput = ""

    private var provider: PRReviewProviderType { providerManager.selectedProviderType }

    var body: some View {
        if provider != .custom {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSearchableText(
                        "Model IDs your CLI accepts but Verdi's list does not include, such as Amazon Bedrock IDs "
                            + "(global.openai.gpt-6.3-astra). They appear in every model picker for \(provider.displayName)."
                    )
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    ForEach(customModels) { entry in
                        HStack {
                            SettingsSearchableText(entry.displayLabel)
                            if !entry.label.isEmpty {
                                SettingsSearchableText(entry.id).foregroundStyle(.secondary)
                            }
                            Spacer()
                            SettingsButton("Remove", systemImage: "minus.circle", role: .destructive) {
                                ReviewCustomModels.remove(id: entry.id, provider: provider)
                                load()
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove model ID \(entry.id)")
                        }
                    }
                    HStack {
                        SettingsTextField("Model ID", text: $newID, prompt: "global.openai.gpt-6.3-astra")
                            .accessibilityIdentifier("custom-model-id-field")
                        SettingsTextField("Label (optional)", text: $newLabel, prompt: "Label (optional)")
                            .accessibilityIdentifier("custom-model-label-field")
                        SettingsButton("Add model ID", systemImage: "plus.circle") {
                            if ReviewCustomModels.add(id: newID, label: newLabel, provider: provider) {
                                newID = ""
                                newLabel = ""
                                load()
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(newID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("custom-model-add")
                        .accessibilityHint("Adds the ID to every model picker. Empty and repeated IDs are ignored.")
                    }

                    Divider()

                    SettingsSearchableText(
                        "Verdi sends the right-hand ID whenever it would send the left-hand one. The CLI default is never replaced."
                    )
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    ForEach(mappings) { mapping in
                        HStack {
                            SettingsSearchableText("\(mapping.from) → \(mapping.to)")
                            Spacer()
                            SettingsButton("Remove", systemImage: "minus.circle", role: .destructive) {
                                ReviewModelIDMap.remove(from: mapping.from, provider: provider)
                                load()
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove mapping from \(mapping.from)")
                        }
                    }
                    HStack {
                        SettingsTextField("Verdi sends", text: $newFrom, prompt: "gpt-6-sol")
                            .accessibilityIdentifier("model-map-from-field")
                        SettingsTextField("Send instead", text: $newTo, prompt: "global.openai.gpt-6-sol")
                            .accessibilityIdentifier("model-map-to-field")
                        SettingsButton("Add mapping", systemImage: "plus.circle") {
                            if ReviewModelIDMap.add(from: newFrom, to: newTo, provider: provider) {
                                newFrom = ""
                                newTo = ""
                                load()
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(newFrom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || newTo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("model-map-add")
                        .accessibilityHint("Replaces the left-hand model ID with the right-hand one in every request.")
                    }

                    if provider == .codex {
                        Divider()
                        costRates
                    }
                }
            } header: {
                SettingsLabel("\(provider.displayName) Custom Model IDs", systemImage: "text.badge.plus")
            }
            .onAppear { load() }
            .onChange(of: provider) { _, _ in load() }
        }
    }

    @ViewBuilder
    private var costRates: some View {
        SettingsSearchableText(
            "Cost rates in USD per million tokens. Codex reports tokens, not a price, so Verdi estimates the cost. "
                + "A rate here wins over Verdi's own table for that model ID. Leave the model ID empty to set the rate "
                + "of the Codex default, which Verdi cannot name. A rate applies to reviews that start after you add it."
        )
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        ForEach(rates) { rate in
            HStack {
                SettingsSearchableText(rate.isCodexDefault ? "Codex default" : rate.model)
                SettingsSearchableText(
                    "input $\(rate.input.formatted()) · cached input $\(rate.cachedInput.formatted()) · output $\(rate.output.formatted())"
                )
                    .foregroundStyle(.secondary)
                Spacer()
                SettingsButton("Remove", systemImage: "minus.circle", role: .destructive) {
                    CodexCostRates.remove(model: rate.model)
                    load()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove cost rate of \(rate.isCodexDefault ? "the Codex default" : rate.model)")
            }
        }
        HStack {
            SettingsTextField("Model ID for the rate", text: $newRateModel, prompt: "Model ID (empty: Codex default)")
                .accessibilityIdentifier("codex-rate-model-field")
            SettingsTextField("Input price", text: $newRateInput, prompt: "Input")
                .accessibilityIdentifier("codex-rate-input-field")
            SettingsTextField("Cached input price", text: $newRateCachedInput, prompt: "Cached input")
                .accessibilityIdentifier("codex-rate-cached-field")
            SettingsTextField("Output price", text: $newRateOutput, prompt: "Output")
                .accessibilityIdentifier("codex-rate-output-field")
            SettingsButton("Add cost rate", systemImage: "plus.circle") {
                guard let prices = newRatePrices,
                      CodexCostRates.add(model: newRateModel, input: prices.input,
                                         cachedInput: prices.cachedInput, output: prices.output) else { return }
                newRateModel = ""
                newRateInput = ""
                newRateCachedInput = ""
                newRateOutput = ""
                load()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(newRatePrices == nil)
            .accessibilityIdentifier("codex-rate-add")
            .accessibilityHint("Adds the rate. A model ID that already has a rate is ignored; remove its rate first.")
        }
    }

    /// nil until all three prices are numbers; an empty cached input price is zero
    private var newRatePrices: (input: Double, cachedInput: Double, output: Double)? {
        let cachedText = newRateCachedInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let input = CodexCostRates.price(from: newRateInput),
              let output = CodexCostRates.price(from: newRateOutput),
              let cachedInput = cachedText.isEmpty ? 0 : CodexCostRates.price(from: cachedText),
              input > 0 || output > 0 else { return nil }
        return (input, cachedInput, output)
    }

    private func load() {
        customModels = ReviewCustomModels.entries(for: provider)
        mappings = ReviewModelIDMap.entries(for: provider)
        rates = CodexCostRates.entries()
    }
}
