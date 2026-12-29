import SwiftUI

/// Lists the repositories my GitHub teams can reach; tick the ones to add to the configured list
struct RepositoryDiscoverySheet: View {
    @Bindable var configStore: ConfigurationStore
    @Environment(\.dismiss) private var dismiss

    @State private var identity = GitHubIdentityStore.current()
    @State private var repositories: [DiscoveredRepository]?
    @State private var isLoading = false
    @State private var failed = false
    @State private var selected: Set<String> = []
    @State private var filter = ""
    @State private var showArchived = false

    /// Already in the configured list, by lowercase "owner/name"
    private var configured: Set<String> { Set(configStore.repositories.map { $0.repoPath.lowercased() }) }

    private var shown: [DiscoveredRepository] {
        (repositories ?? []).filter { repo in
            (showArchived || !repo.isArchived)
                && (filter.isEmpty || repo.fullName.localizedStandardContains(filter) || repo.teams.contains { $0.localizedStandardContains(filter) })
        }
    }

    private var addable: [DiscoveredRepository] { shown.filter { !configured.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SettingsSearchableText("Repositories from my teams")
                    .font(AppTypography.font(.headline))
                Spacer()
                if let identity {
                    SettingsLabel("gh CLI · \(identity.login) · \(identity.teams.count) team\(identity.teams.count == 1 ? "" : "s")", systemImage: "terminal")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                // Always reachable, whatever state the body is in; Escape closes too
                SettingsButton("Close", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
            }
            .padding()

            Divider()

            if isLoading {
                ProgressView("Asking GitHub for each team's repositories…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if identity == nil {
                SettingsUnavailableView("GitHub identity not known", systemImage: "person.crop.circle.badge.questionmark",
                                       description: "Press Refresh teams in Settings → Watch first, or run a query with Involvement set to Needs me.")
            } else if identity?.teams.isEmpty == true {
                SettingsUnavailableView("No teams", systemImage: "person.3",
                                       description: "GitHub returned no teams for this account. The gh token needs the read:org scope: gh auth refresh -s read:org")
            } else if failed {
                SettingsUnavailableView("Could not list repositories", systemImage: "exclamationmark.triangle",
                                       description: "Every team lookup failed. Check the gh session and that the token has read:org.")
            } else {
                HStack {
                    SettingsTextField("Filter by name or team", text: $filter)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    SettingsToggle("Show archived", isOn: $showArchived)
                        .toggleStyle(.checkbox)
                    Spacer()
                    SettingsButton("Select all new") { selected = Set(addable.map(\.id)) }
                        .controlSize(.small)
                        .disabled(addable.isEmpty)
                    SettingsButton("None") { selected = [] }
                        .controlSize(.small)
                        .disabled(selected.isEmpty)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                List(shown) { repo in
                    DiscoveredRepositoryRow(
                        repository: repo,
                        isConfigured: configured.contains(repo.id),
                        isSelected: Binding(
                            get: { selected.contains(repo.id) },
                            set: { on in if on { selected.insert(repo.id) } else { selected.remove(repo.id) } }
                        )
                    )
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    SettingsSearchableText("\(shown.count) repositories, \(shown.count - addable.count) already configured · new repos will use gh CLI (\(identity?.login ?? "current account"))")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    SettingsButton("Cancel") { dismiss() }
                    SettingsButton("Add \(selected.count) selected") { addSelected() }
                        .buttonStyle(.consistentPrimary)
                        .disabled(selected.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
                .padding()
            }
        }
        .frame(width: 640, height: 520)
        .task { await load() }
    }

    private func load() async {
        guard let identity else { return }
        isLoading = true
        defer { isLoading = false }
        let found = await GitHubRepositoryDiscovery.discover(identity: identity)
        failed = found == nil
        repositories = found
    }

    /// Adds each ticked repository with its name as display name; the clone is found later by the search folders
    private func addSelected() {
        guard let identity else { return }
        for repo in shown where selected.contains(repo.id) && !configured.contains(repo.id) {
            configStore.addRepository(ConfiguredRepository(
                displayName: repo.name,
                owner: repo.owner,
                repoName: repo.name,
                githubAccount: identity.login
            ))
        }
        dismiss()
    }
}

/// One candidate: checkbox, name, the teams it came through, archived or already-configured tags
private struct DiscoveredRepositoryRow: View {
    let repository: DiscoveredRepository
    let isConfigured: Bool
    @Binding var isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SettingsToggle("", isOn: $isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(isConfigured)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    SettingsSearchableText(repository.fullName)
                        .font(AppTypography.font(.callout))
                    if isConfigured {
                        SettingsSearchableText("configured")
                            .font(AppTypography.font(.caption2))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.appSuccess.opacity(0.15))
                            .foregroundStyle(Color.appSuccess)
                            .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                    }
                    if repository.isArchived {
                        SettingsSearchableText("archived")
                            .font(AppTypography.font(.caption2))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.gray.opacity(0.15))
                            .foregroundStyle(.secondary)
                            .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                    }
                }
                SettingsSearchableText(repository.teams.joined(separator: ", "))
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .opacity(isConfigured ? 0.6 : 1)
    }
}
