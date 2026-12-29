import SwiftUI

/// Picks how findings are labelled: standard, Copilot style, or custom words per level.
/// Bound to an optional so a repository can say "follow the app default".
struct SeveritySchemePicker: View {
    /// nil means "app default"; only offered when `allowsDefault` is on
    @Binding var scheme: SeverityScheme?
    var allowsDefault = true

    private enum Selection: Hashable { case appDefault, kind(SeverityScheme.Kind) }

    private var selection: Binding<Selection> {
        Binding(
            get: {
                guard let scheme else { return .appDefault }
                return .kind(scheme.kind)
            },
            set: { new in
                switch new {
                case .appDefault: scheme = nil
                case .kind(.standard): scheme = .standard
                case .kind(.copilot): scheme = .copilot
                case .kind(.custom): scheme = .custom((scheme ?? SeveritySchemeSettings.appDefault).words)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsPicker("Severity labels", selection: selection) {
                if allowsDefault {
                    SettingsSearchableText("App default (\(SeveritySchemeSettings.appDefault.promptWordList))").tag(Selection.appDefault)
                }
                ForEach(SeverityScheme.Kind.allCases) { kind in
                    SettingsSearchableText(kind.displayName).tag(Selection.kind(kind))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("severity-scheme-picker")

            if let current = scheme, current.kind == .custom {
                // One word per level; clearing a word turns that level off
                ForEach(RecommendationSeverity.allCases.sorted { $0.sortOrder < $1.sortOrder }, id: \.self) { level in
                    HStack {
                        Image(systemName: level.icon)
                            .frame(width: 18)
                        SettingsSearchableText(level.rawValue.capitalized)
                            .frame(width: 90, alignment: .leading)
                        SettingsTextField("leave empty to turn off", text: wordBinding(for: level))
                            .textFieldStyle(.roundedBorder)
                    }
                    .font(AppTypography.font(.callout))
                }
            }

            if let current = scheme ?? (allowsDefault ? SeveritySchemeSettings.appDefault : nil) {
                SettingsSearchableText("Agents are asked for: \(current.promptWordList). \(current.prioritySentence) The words appear on the chips, in the comment picker and in posted comments; reviews are stored in the standard words so nothing breaks when you change this.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func wordBinding(for level: RecommendationSeverity) -> Binding<String> {
        Binding(
            get: { scheme?.words[level.rawValue] ?? "" },
            set: { word in
                var current = scheme ?? SeverityScheme.custom(SeveritySchemeSettings.appDefault.words)
                current.kind = .custom
                current.words[level.rawValue] = word
                scheme = current
            }
        )
    }
}

/// The app-wide default, for the Review pane
struct DefaultSeveritySchemeSection: View {
    @State private var scheme: SeverityScheme? = SeveritySchemeSettings.appDefault

    var body: some View {
        Section {
            SeveritySchemePicker(scheme: $scheme, allowsDefault: false)
                .onChange(of: scheme) { _, value in
                    if let value { SeveritySchemeSettings.appDefault = value }
                }
        } header: {
            SettingsLabel("Severity Labels", systemImage: "flag.fill")
        } footer: {
            SettingsSearchableText("Default for every repository; a repository can pick its own in Settings → Repositories. Copilot style matches the high, medium, low wording GitHub Copilot uses on its review comments.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}
