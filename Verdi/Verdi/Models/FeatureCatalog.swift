import Foundation

// MARK: - Model

/// One feature as listed in FEATURES.md
struct CatalogFeature: Identifiable, Equatable, Sendable {
    let name: String
    let summary: String

    var id: String { name }
}

/// A `##` heading in FEATURES.md and the bullets under it
struct CatalogSection: Identifiable, Equatable, Sendable {
    let title: String
    let features: [CatalogFeature]

    var id: String { title }
}

/// The feature list shipped with the app, parsed from the bundled FEATURES.md so the repository
/// file stays the single source of truth
struct FeatureCatalog: Equatable, Sendable {
    /// The `#` title, without the hash
    let title: String
    /// Paragraphs before the first `##` heading
    let introduction: String
    let sections: [CatalogSection]

    var featureCount: Int { sections.reduce(0) { $0 + $1.features.count } }

    /// Sections whose title or features match `query`, with non-matching features dropped;
    /// an empty query returns everything
    func filtered(by query: String) -> [CatalogSection] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return sections }
        return sections.compactMap { section in
            if section.title.localizedStandardContains(needle) { return section }
            let matching = section.features.filter {
                $0.name.localizedStandardContains(needle) || $0.summary.localizedStandardContains(needle)
            }
            return matching.isEmpty ? nil : CatalogSection(title: section.title, features: matching)
        }
    }

    // MARK: Parsing

    /// Parses the markdown convention used by FEATURES.md:
    /// `# Title`, introduction paragraphs, `## Section`, and `- **Name** -- summary` bullets.
    /// Plain lines under a section are ignored; a bullet without a bold name is ignored too.
    static func parse(markdown: String) -> FeatureCatalog {
        var title = ""
        var introLines: [String] = []
        var sections: [CatalogSection] = []
        var currentTitle: String?
        var currentFeatures: [CatalogFeature] = []

        func closeSection() {
            if let currentTitle {
                sections.append(CatalogSection(title: currentTitle, features: currentFeatures))
            }
            currentFeatures = []
        }

        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                closeSection()
                currentTitle = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("# ") {
                title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if currentTitle == nil {
                introLines.append(line)
            } else if line.hasPrefix("- "), let feature = parseBullet(String(line.dropFirst(2))) {
                currentFeatures.append(feature)
            }
        }
        closeSection()

        let introduction = introLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FeatureCatalog(title: title, introduction: introduction, sections: sections)
    }

    /// `**Name** -- summary`, also accepting an em dash or a colon as the separator
    static func parseBullet(_ text: String) -> CatalogFeature? {
        guard text.hasPrefix("**") else { return nil }
        let afterOpen = text.dropFirst(2)
        guard let close = afterOpen.range(of: "**") else { return nil }
        let name = String(afterOpen[..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        var rest = String(afterOpen[close.upperBound...]).trimmingCharacters(in: .whitespaces)
        for separator in ["--", "—", "–", ":"] where rest.hasPrefix(separator) {
            rest = String(rest.dropFirst(separator.count))
            break
        }
        return CatalogFeature(name: name, summary: rest.trimmingCharacters(in: .whitespaces))
    }

    // MARK: Bundled copy

    /// FEATURES.md as built into the app; nil when the resource is missing from the bundle
    static func bundled(in bundle: Bundle = VerdiResources.bundle) -> FeatureCatalog? {
        guard let url = bundle.url(forResource: "FEATURES", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(markdown: markdown)
    }
}
