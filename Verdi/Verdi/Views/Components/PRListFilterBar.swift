import SwiftUI

/// Search field plus a repository menu, the same on every PR list. Repositories come from the
/// items on screen, so the menu never offers a choice that would show nothing.
struct PRListFilterBar<Extra: View>: View {
    @Binding var searchText: String
    /// nil means every repository
    @Binding var repoPath: String?
    /// Repository paths present in the list, any order
    let repoPaths: [String]
    var placeholder = "Search PRs…"
    /// Names the parts for automation, as "<prefix>-search", "<prefix>-search-clear" and
    /// "<prefix>-repository". Every list uses the same bar, so without a prefix per list their
    /// fields cannot be told apart in the accessibility tree.
    var accessibilityPrefix: String?
    @ViewBuilder var extra: () -> Extra

    init(searchText: Binding<String>, repoPath: Binding<String?>, repoPaths: [String], placeholder: String = "Search PRs…",
         accessibilityPrefix: String? = nil,
         @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        _searchText = searchText
        _repoPath = repoPath
        self.repoPaths = repoPaths
        self.placeholder = placeholder
        self.accessibilityPrefix = accessibilityPrefix
        self.extra = extra
    }

    /// The placeholder without its ellipsis, which is what a screen reader should say
    private var searchLabel: String { placeholder.replacing("…", with: "") }

    private func identifier(_ part: String) -> String {
        guard let accessibilityPrefix else { return "" }
        return "\(accessibilityPrefix)-\(part)"
    }

    private var sortedRepos: [String] { Array(Set(repoPaths)).sorted { $0.lowercased() < $1.lowercased() } }

    var body: some View {
        HStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(placeholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(searchLabel)
                    .accessibilityIdentifier(identifier("search"))
                if !searchText.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { searchText = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear the filter")
                        .accessibilityIdentifier(identifier("search-clear"))
                }
            }
            .padding(6)
            .background(Color.appEditorBackground)
            .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))

            if sortedRepos.count > 1 {
                Picker("Repository", selection: $repoPath) {
                    Text("All repositories").tag(String?.none)
                    ForEach(sortedRepos, id: \.self) { path in
                        Text(PRListFilter.menuLabel(for: path, among: sortedRepos)).tag(String?.some(path))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
                .accessibilityIdentifier(identifier("repository"))
            }

            extra()
        }
    }
}

/// Shared matching rules so every list filters the same way: number, title, author or note,
/// case-insensitively, and the repository when one is chosen
enum PRListFilter {
    /// How a repository is named in the filter menu: its own name, or the full owner/name when
    /// another repository on screen shares that name.
    ///
    /// A repository that changed owner appears under both, because reviews from before the move
    /// carry the old path. Two rows reading the same word cannot be told apart, and picking one
    /// filters to a set the other row also claims to show.
    static func menuLabel(for path: String, among paths: [String]) -> String {
        let name = repositoryName(of: path)
        let shared = paths.filter { repositoryName(of: $0).lowercased() == name.lowercased() }.count > 1
        return shared ? path : name
    }

    static func repositoryName(of path: String) -> String {
        path.components(separatedBy: "/").last.flatMap { $0.isEmpty ? nil : $0 } ?? path
    }

    /// The All PRs list, filtered. A function rather than a view's private property, because the
    /// panel's header counts the same rows the list shows.
    static func workItems(_ items: [WorkItem], search: String, repoPath: String?) -> [WorkItem] {
        items.filter {
            matches(search: search, repoPath: repoPath, itemRepoPath: $0.repoPath ?? "",
                    fields: [$0.id, $0.title, $0.author])
        }
    }

    static func matches(search: String, repoPath: String?, itemRepoPath: String, fields: [String?]) -> Bool {
        if let repoPath, itemRepoPath.lowercased() != repoPath.lowercased() { return false }
        let needle = search.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return fields.contains { $0?.localizedStandardContains(needle) ?? false }
    }
}
