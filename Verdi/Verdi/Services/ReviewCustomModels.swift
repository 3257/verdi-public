import Foundation

struct CustomModelID: Equatable, Identifiable, Sendable {
    let id: String
    let label: String

    var displayLabel: String { label.isEmpty ? id : label }
}

struct ModelIDMapping: Equatable, Identifiable, Sendable {
    let from: String
    let to: String

    var id: String { from }
}

/// Model IDs a provider's CLI accepts but Verdi's release-maintained catalog does not list,
/// stored separately for each provider like every other model setting.
enum ReviewCustomModels {
    static func key(for provider: PRReviewProviderType) -> String {
        "review.models.custom.\(provider.rawValue)"
    }

    static func entries(for provider: PRReviewProviderType, defaults: UserDefaults = .standard) -> [CustomModelID] {
        guard provider != .custom,
              let stored = defaults.array(forKey: key(for: provider)) as? [[String: String]] else { return [] }
        return stored.compactMap { row in
            guard let id = row["id"]?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
            return CustomModelID(id: id, label: row["label"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
    }

    /// False when the ID is empty or already listed for the provider, in the catalog or among the custom IDs.
    @discardableResult
    static func add(id: String, label: String = "", provider: PRReviewProviderType,
                    defaults: UserDefaults = .standard) -> Bool {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider != .custom, !id.isEmpty,
              !PRReviewProviderRegistry.make(type: provider).modelCatalog.choices.contains(where: { $0.id == id }) else { return false }
        var current = entries(for: provider, defaults: defaults)
        guard !current.contains(where: { $0.id == id }) else { return false }
        current.append(CustomModelID(id: id, label: label.trimmingCharacters(in: .whitespacesAndNewlines)))
        save(current, for: provider, defaults: defaults)
        return true
    }

    static func remove(id: String, provider: PRReviewProviderType, defaults: UserDefaults = .standard) {
        save(entries(for: provider, defaults: defaults).filter { $0.id != id }, for: provider, defaults: defaults)
    }

    private static func save(_ entries: [CustomModelID], for provider: PRReviewProviderType, defaults: UserDefaults) {
        defaults.set(entries.map { ["id": $0.id, "label": $0.label] }, forKey: key(for: provider))
    }
}

/// `from → to` rewrites applied where a provider request's model becomes a CLI argument.
/// An empty model means the CLI default and is never rewritten.
enum ReviewModelIDMap {
    static func key(for provider: PRReviewProviderType) -> String {
        "review.models.map.\(provider.rawValue)"
    }

    static func entries(for provider: PRReviewProviderType, defaults: UserDefaults = .standard) -> [ModelIDMapping] {
        guard provider != .custom,
              let stored = defaults.array(forKey: key(for: provider)) as? [[String: String]] else { return [] }
        return stored.compactMap { row in
            guard let from = row["from"], let to = row["to"], !from.isEmpty, !to.isEmpty else { return nil }
            return ModelIDMapping(from: from, to: to)
        }
    }

    /// False when either side is empty or the left-hand ID already has a row.
    @discardableResult
    static func add(from: String, to: String, provider: PRReviewProviderType,
                    defaults: UserDefaults = .standard) -> Bool {
        let from = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider != .custom, !from.isEmpty, !to.isEmpty, from != to else { return false }
        var current = entries(for: provider, defaults: defaults)
        guard !current.contains(where: { $0.from == from }) else { return false }
        current.append(ModelIDMapping(from: from, to: to))
        save(current, for: provider, defaults: defaults)
        return true
    }

    static func remove(from: String, provider: PRReviewProviderType, defaults: UserDefaults = .standard) {
        save(entries(for: provider, defaults: defaults).filter { $0.from != from }, for: provider, defaults: defaults)
    }

    static func resolved(_ model: String?, provider: PRReviewProviderType, defaults: UserDefaults = .standard) -> String? {
        guard let model, !model.isEmpty else { return model }
        return entries(for: provider, defaults: defaults).first { $0.from == model }?.to ?? model
    }

    private static func save(_ entries: [ModelIDMapping], for provider: PRReviewProviderType, defaults: UserDefaults) {
        defaults.set(entries.map { ["from": $0.from, "to": $0.to] }, forKey: key(for: provider))
    }
}
