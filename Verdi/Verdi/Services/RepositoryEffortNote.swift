import Foundation

/// The caption that tells a repository's effort replaces the one its preset sets
enum RepositoryEffortNote {
    static func text(repositoryEffort: String?, presetEffort: String?, presetName: String) -> String? {
        guard let repositoryEffort, let presetEffort, repositoryEffort != presetEffort else { return nil }
        return "This repository's effort replaces the effort that \(presetName) sets."
    }
}
