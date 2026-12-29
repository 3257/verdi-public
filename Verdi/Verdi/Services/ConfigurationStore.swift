import Foundation

/// Manages user-configured repositories
@MainActor @Observable
final class ConfigurationStore {
    /// Shared singleton instance for app-wide configuration
    static let shared = ConfigurationStore()

    private(set) var repositories: [ConfiguredRepository] = []

    private let repositoriesStorage: StorageProvider
    /// The saved file exists but could not be decoded; saving is refused so it is never replaced
    private(set) var readFailed = false
    /// Changes in this session that are not on disk
    private(set) var hasUnsavedChanges = false

    /// Envelope version of repositories.json
    static let schemaVersion: StorageSchema.Version = 1
    private let encoder = JSONEncoder()

    // MARK: - Initialization

    init(repositoriesStorage: StorageProvider? = nil) {
        self.repositoriesStorage = repositoriesStorage ?? fixtureAwareStorage(
            subdirectory: "Verdi",
            filename: "repositories.json"
        )
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    // MARK: - Load & Save

    func load() {
        loadRepositories()
        RepositoryOverrideIndex.update(from: repositories)
    }

    private func loadRepositories() {
        do {
            if let data = try repositoriesStorage.load() {
                repositories = try StorageSchema.decode([ConfiguredRepository].self, from: data, version: Self.schemaVersion)
                readFailed = false
            } else {
                // First launch: use defaults
                readFailed = false
                repositories = ConfiguredRepository.defaults
                saveRepositories()
            }
        } catch {
            Logger.error("ConfigurationStore", "Failed to load repositories", error: error)
            repositoriesStorage.preserveUnreadableData()
            repositories = ConfiguredRepository.defaults
            readFailed = true
        }
    }

    /// After a failed read: save from now on, starting with the repositories added since. The
    /// unreadable file was copied beside itself when it failed to load.
    func saveDespiteUnreadableFile() {
        guard readFailed else { return }
        readFailed = false
        saveRepositories()
    }

    /// Read the file again, as after restoring it, keeping the repositories added while it was unreadable
    func retryUnreadableFile() {
        guard readFailed else { return }
        let addedMeanwhile = repositories
        load()
        guard !readFailed else {
            repositories = addedMeanwhile
            return
        }
        let known = Set(repositories.map(\.id))
        let missing = addedMeanwhile.filter { !known.contains($0.id) }
        guard !missing.isEmpty else { return }
        repositories += missing
        saveRepositories()
    }

    private func saveRepositories() {
        // Subprocess setup reads the per-repository overrides off the main actor
        RepositoryOverrideIndex.update(from: repositories)
        // A file this version cannot read (corrupt, or written by a newer Verdi) stays untouched;
        // edits made meanwhile live in memory until a reload reads it.
        guard !readFailed else {
            hasUnsavedChanges = true
            Logger.warning("ConfigurationStore", "Not saving repositories: the saved file could not be read")
            return
        }
        do {
            let data = try StorageSchema.encode(repositories, version: Self.schemaVersion, encoder: encoder)
            try repositoriesStorage.save(data)
            hasUnsavedChanges = false
        } catch {
            hasUnsavedChanges = true
            Logger.error("ConfigurationStore", "Failed to save repositories", error: error)
        }
    }

    // MARK: - Repository CRUD

    func addRepository(_ repo: ConfiguredRepository) {
        repositories.append(repo)
        saveRepositories()
    }

    func updateRepository(_ repo: ConfiguredRepository) {
        if let index = repositories.firstIndex(where: { $0.id == repo.id }) {
            repositories[index] = repo
            saveRepositories()
        }
    }

    func deleteRepository(id: UUID) {
        repositories.removeAll { $0.id == id }
        saveRepositories()
    }

    // MARK: - Computed Properties

    var enabledRepositories: [ConfiguredRepository] {
        repositories.filter(\.isEnabled)
    }

    func repositories(withTag tag: String) -> [ConfiguredRepository] {
        repositories.filter { $0.tags.contains(tag) }
    }

    /// Get a repository by its repoPath (owner/name format)
    func repository(forPath path: String) -> ConfiguredRepository? {
        repositories.first { $0.repoPath == path }
    }

    /// The configured repository other than `id` with the same owner/name, ignoring case and
    /// surrounding spaces. The app keys lookups by repository path, so the editor refuses a
    /// second entry for one path.
    static func duplicate(of repoPath: String, excluding id: UUID?,
                          in repositories: [ConfiguredRepository]) -> ConfiguredRepository? {
        let wanted = repoPath.trimmingCharacters(in: .whitespaces).lowercased()
        return repositories.first { $0.id != id && $0.repoPath.lowercased() == wanted }
    }
}
