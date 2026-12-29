import SwiftUI

/// Bitrise token editor shown under the Bitrise toggle in General settings.
struct BitriseTokenSettingsSection: View {
    private var credentialStore: CredentialStoreProtocol { CredentialStoreProvider.shared }

    @State private var token = ""
    @State private var savedToken = ""
    @State private var showToken = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsLabel("Bitrise Personal Access Token", systemImage: "key")
                .font(AppTypography.font(.subheadline))

            HStack(spacing: 10) {
                Group {
                    if showToken {
                        SettingsTextField("Personal Access Token", text: $token)
                    } else {
                        SettingsSecureField("Personal Access Token", text: $token)
                    }
                }
                .textFieldStyle(.roundedBorder)

                Button {
                    showToken.toggle()
                } label: {
                    Image(systemName: showToken ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(showToken ? "Hide token" : "Show token")
            }

            SettingsSearchableText("When a review finds a failed optional check that links a Bitrise build, Verdi asks Bitrise (read-only) for the failing tests, or the failed steps, and gives them to the review. Those test names and messages go to the review provider. The token is stored in Keychain.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            HStack {
                Link(destination: URL(string: "https://app.bitrise.io/me/account/security")!) {
                    SettingsLabel("Create token on Bitrise…", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)

                Spacer()

                SettingsButton("Clear") {
                    token = ""
                    save()
                }
                .buttonStyle(.bordered)
                .disabled(token.isEmpty && savedToken.isEmpty)

                SettingsButton("Save Changes", action: save)
                    .buttonStyle(.consistentPrimary)
                    .disabled(token == savedToken)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .padding(.leading, 28)
        .padding(.vertical, 8)
        .onAppear(perform: load)
    }

    private func load() {
        token = credentialStore.bitriseToken ?? ""
        savedToken = token
    }

    private func save() {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var store = credentialStore
        store.bitriseToken = trimmed.isEmpty ? nil : trimmed
        load()
    }
}
