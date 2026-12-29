import Foundation

/// A person's own price for one Codex model, in USD per million tokens. An empty `model` is the
/// Codex default: every run for which Verdi passes no `--model`.
struct CodexCostRate: Equatable, Identifiable, Sendable {
    let model: String
    let input: Double
    let cachedInput: Double
    let output: Double

    var id: String { model.lowercased() }
    var isCodexDefault: Bool { model.isEmpty }
    var rate: CodexPricing.Rate { CodexPricing.Rate(input: input, cachedInput: cachedInput, output: output) }
}

/// Rates typed in Settings. They win over the release-maintained table in `CodexPricing`, so a
/// model the table lacks, a price that differs on another platform, and the Codex default (which
/// Verdi cannot name, because it never reads the Codex configuration) all get a cost.
enum CodexCostRates {
    static let key = "review.codex.costRates"

    static func entries(defaults: UserDefaults = .standard) -> [CodexCostRate] {
        guard let stored = defaults.array(forKey: key) as? [[String: Any]] else { return [] }
        return stored.compactMap { row in
            guard let model = row["model"] as? String,
                  let input = (row["input"] as? NSNumber)?.doubleValue,
                  let cachedInput = (row["cachedInput"] as? NSNumber)?.doubleValue,
                  let output = (row["output"] as? NSNumber)?.doubleValue else { return nil }
            return CodexCostRate(model: model, input: input, cachedInput: cachedInput, output: output)
        }
    }

    /// False when the model already has a row, a price is negative or not a number, or every price is zero.
    @discardableResult
    static func add(model: String, input: Double, cachedInput: Double, output: Double,
                    defaults: UserDefaults = .standard) -> Bool {
        let rate = CodexCostRate(model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                                 input: input, cachedInput: cachedInput, output: output)
        let prices = [input, cachedInput, output]
        guard prices.allSatisfy({ $0.isFinite && $0 >= 0 }), prices.contains(where: { $0 > 0 }) else { return false }
        var current = entries(defaults: defaults)
        guard !current.contains(where: { $0.id == rate.id }) else { return false }
        current.append(rate)
        save(current, defaults: defaults)
        return true
    }

    static func remove(model: String, defaults: UserDefaults = .standard) {
        save(entries(defaults: defaults).filter { $0.id != model.lowercased() }, defaults: defaults)
    }

    /// A price as a person types it, with a point or a comma as the decimal separator
    static func price(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacing(",", with: ".")
        guard let value = Double(trimmed), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func save(_ entries: [CodexCostRate], defaults: UserDefaults) {
        defaults.set(entries.map { rate -> [String: Any] in
            ["model": rate.model, "input": rate.input, "cachedInput": rate.cachedInput, "output": rate.output]
        }, forKey: key)
    }
}
