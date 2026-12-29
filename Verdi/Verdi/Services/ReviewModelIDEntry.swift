import Foundation

/// A model ID typed into a model picker instead of picked from its list
enum ReviewModelIDEntry {
    /// Picker tag of the "Type a model ID…" item; never stored as a model
    static let tag = "typeModelID"
    static let menuLabel = "Type a model ID…"

    /// The trimmed ID to select, or nil for empty input. An ID the pickers do not list yet joins
    /// the provider's custom model IDs, so every other picker offers it too.
    static func submit(_ text: String, provider: PRReviewProviderType, defaults: UserDefaults = .standard) -> String? {
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id != tag else { return nil }
        _ = ReviewCustomModels.add(id: id, provider: provider, defaults: defaults)
        return id
    }
}
