import AppKit
import SwiftUI

/// Version, links and the full feature list from the bundled FEATURES.md.
/// Shown as the About pane in Settings and in the window behind the application menu's About item.
/// A grouped form like every other pane, so it scrolls and insets the same way.
struct AboutView: View {
    @State private var query = ""
    @Environment(\.settingsSearchScope) private var searchScope

    private let catalog = FeatureCatalog.bundled()

    private var sections: [CatalogSection] {
        catalog?.filtered(by: "\(query) \(searchScope.query)") ?? []
    }
    private var shown: Int { sections.reduce(0) { $0 + $1.features.count } }

    var body: some View {
        Form {
            Section {
                AboutHeader()
            }

            if let catalog {
                Section {
                    SettingsTextField("Filter features", text: $query, prompt: "Filter by name or description")
                        .textFieldStyle(.roundedBorder)
                } header: {
                    SettingsLabel("What the app does", systemImage: "list.bullet.rectangle")
                } footer: {
                    SettingsSearchableText(query.isEmpty
                         ? "\(catalog.featureCount) features in \(catalog.sections.count) areas, from FEATURES.md in the repository."
                         : "\(shown) of \(catalog.featureCount) features match.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }

                if sections.isEmpty {
                    Section {
                        ContentUnavailableView.search(text: query)
                    }
                } else {
                    ForEach(sections) { section in
                        SettingsSection(section.title) {
                            ForEach(section.features) { feature in
                                FeatureRow(feature: feature)
                            }
                        }
                    }
                }
            } else {
                Section {
                    SettingsUnavailableView(
                        "Feature list not bundled",
                        systemImage: "doc.questionmark",
                        description: "FEATURES.md is missing from the app bundle. It lives at the repository root and is added through project.yml.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Header

/// App icon, name, version and what the app is for
private struct AboutHeader: View {

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                SettingsSearchableText(AppInfo.name)
                    .font(AppTypography.font(.title2).bold())
                SettingsSearchableText("Version \(AppInfo.version) (\(AppInfo.build))")
                    .font(AppTypography.font(.callout))
                    .foregroundStyle(.secondary)
                SettingsSearchableText("AI-powered GitHub pull request reviews with the cost of every review in view.")
                    .font(AppTypography.font(.callout))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Row

/// Name in bold, summary beneath, fully wrapped
private struct FeatureRow: View {
    let feature: CatalogFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsSearchableText(feature.name)
                .font(AppTypography.font(.body).bold())
            SettingsSearchableText(feature.summary)
                .font(AppTypography.font(.callout))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - App info

/// Name and version strings from the bundle, with fallbacks so previews and tests never show blanks
enum AppInfo {
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Verdi"
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }
}

#Preview {
    AboutView()
        .frame(width: 650, height: 600)
}
