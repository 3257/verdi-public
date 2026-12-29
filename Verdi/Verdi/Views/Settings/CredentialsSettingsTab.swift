import SwiftUI

/// GitHub token editor shown alongside the connection mode in General settings.
struct GitHubTokenSettingsSection: View {
    private let credentialStore: CredentialStoreProtocol = CredentialStoreProvider.shared
    private let githubInstance = ConfiguredGitHubInstance.default

    @State private var githubToken = ""
    @State private var originalGitHubToken = ""
    @State private var showGitHubToken = false
    @State private var featureFlags = FeatureFlags.shared
    @State private var profiles: [GitHubTokenProfileDraft] = []
    @State private var originalProfiles: [GitHubTokenProfileDraft] = []
    @State private var deletedProfileIDs: Set<UUID> = []

    private var hasChanges: Bool {
        githubToken != originalGitHubToken || profiles != originalProfiles || !deletedProfileIDs.isEmpty
    }

    private var defaultTokenDescription: String {
        switch featureFlags.githubAuthMode {
        case .ghCLI:
            return "Standby while gh CLI session is the primary connection. It is not automatically used if a CLI request fails."
        case .ghCLIWithToken:
            return "Used by repositories set to App default. gh CLI runs with this token instead of the signed-in session."
        case .restAPI:
            return "Used by repositories set to App default for direct GitHub API requests; gh CLI is the request fallback."
        }
    }

    private var hasIncompleteProfile: Bool {
        profiles.contains {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.token.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if featureFlags.githubAuthMode == .ghCLI {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        SettingsSearchableText("Primary connection: gh CLI session")
                            .font(AppTypography.font(.subheadline))
                        SettingsSearchableText("The default PAT below is not automatically used in this mode. Select a named PAT profile for a repository as a per-repository fallback, or switch Connection to a token mode to use the default PAT app-wide.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "terminal.fill")
                        .foregroundStyle(Color.appSuccess)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            }

            VStack(alignment: .leading, spacing: 12) {
                SettingsLabel("Default Personal Access Token", systemImage: "key")
                    .font(AppTypography.font(.subheadline))

                HStack(spacing: 10) {
                    Group {
                        if showGitHubToken {
                            SettingsTextField("Personal Access Token", text: $githubToken)
                        } else {
                            SettingsSecureField("Personal Access Token", text: $githubToken)
                        }
                    }
                    .textFieldStyle(.roundedBorder)

                    Button {
                        showGitHubToken.toggle()
                    } label: {
                        Image(systemName: showGitHubToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showGitHubToken ? "Hide token" : "Show token")
                }

                SettingsSearchableText(defaultTokenDescription)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)

                HStack {
                    Link(destination: URL(string: "https://github.com/settings/tokens/new")!) {
                        SettingsLabel("Create token on GitHub…", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    SettingsButton("Clear default") {
                        githubToken = ""
                    }
                    .buttonStyle(.bordered)
                    .disabled(githubToken.isEmpty)
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SettingsLabel("Per-repository PAT fallbacks", systemImage: "person.crop.rectangle.stack")
                        .font(AppTypography.font(.subheadline))
                    Spacer()
                    Button {
                        profiles.append(GitHubTokenProfileDraft(id: UUID(), name: "", token: ""))
                    } label: {
                        SettingsLabel("Add profile", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }

                SettingsSearchableText("Give each token a recognizable name, then select it for a repository under Settings → Repositories → GitHub account or token. This explicitly uses that PAT instead of the app default or gh CLI session. Secrets are stored in Keychain.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)

                if profiles.isEmpty {
                    SettingsSearchableText("No named profiles yet.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                } else {
                    ForEach($profiles) { $profile in
                        profileEditor(profile: $profile)
                    }
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            HStack {
                if hasIncompleteProfile {
                    SettingsSearchableText("Complete each profile name and token, or remove the unfinished profile.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                SettingsButton("Save Changes", action: saveChanges)
                    .buttonStyle(.consistentPrimary)
                    .disabled(!hasChanges || hasIncompleteProfile)
            }
        }
        .padding(.leading, 28)
        .padding(.vertical, 8)
        .onAppear(perform: loadCredentials)
    }

    @ViewBuilder
    private func profileEditor(profile: Binding<GitHubTokenProfileDraft>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SettingsSearchableText("Profile name")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) {
                    remove(profile.wrappedValue)
                } label: {
                    SettingsLabel("Remove", systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .help("Remove this token profile when changes are saved")
            }

            SettingsTextField("e.g. Work, Personal, or organization name", text: profile.name)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 10) {
                Group {
                    if profile.showToken.wrappedValue {
                        SettingsTextField("Personal Access Token", text: profile.token)
                    } else {
                        SettingsSecureField("Personal Access Token", text: profile.token)
                    }
                }
                .textFieldStyle(.roundedBorder)

                Button {
                    profile.showToken.wrappedValue.toggle()
                } label: {
                    Image(systemName: profile.showToken.wrappedValue ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(profile.showToken.wrappedValue ? "Hide token" : "Show token")
            }
        }
        .padding(12)
        .background(.background.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
    }

    private func loadCredentials() {
        githubToken = credentialStore.githubToken(for: githubInstance) ?? ""
        profiles = credentialStore.githubTokenProfiles(for: githubInstance).map { profile in
            GitHubTokenProfileDraft(
                id: profile.id,
                name: profile.name,
                token: credentialStore.githubToken(for: profile.id, instance: githubInstance) ?? ""
            )
        }
        originalGitHubToken = githubToken
        originalProfiles = profiles
        deletedProfileIDs = []
    }

    private func saveChanges() {
        credentialStore.setGithubToken(githubToken.isEmpty ? nil : githubToken, for: githubInstance)

        for profileDraft in profiles {
            let profile = GitHubTokenProfile(
                id: profileDraft.id,
                name: profileDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            credentialStore.saveGithubTokenProfile(profile, token: profileDraft.token, for: githubInstance)
        }

        for profileID in deletedProfileIDs {
            credentialStore.deleteGithubTokenProfile(profileID, for: githubInstance)
        }

        loadCredentials()
        NotificationCenter.default.post(name: .githubTokenDidChange, object: nil)
    }

    private func remove(_ draft: GitHubTokenProfileDraft) {
        if originalProfiles.contains(where: { $0.id == draft.id }) {
            deletedProfileIDs.insert(draft.id)
        }
        profiles.removeAll { $0.id == draft.id }
    }
}

private struct GitHubTokenProfileDraft: Identifiable, Equatable {
    let id: UUID
    var name: String
    var token: String
    var showToken = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.token == rhs.token
    }
}

extension Notification.Name {
    static let githubTokenDidChange = Notification.Name("githubTokenDidChange")
}
