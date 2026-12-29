import Foundation
import Testing
@testable import Verdi

@Suite("Feature Catalog")
struct FeatureCatalogTests {
    @Test("Shared resources live in the framework independently of an application host")
    func frameworkResources() {
        #expect(VerdiResources.bundle.bundleURL.pathExtension == "framework")
        #expect(VerdiResources.bundle.url(forResource: "FEATURES", withExtension: "md") != nil)
        #expect(VerdiResources.bundle.url(forResource: "PaletteLicenses", withExtension: "txt") != nil)
    }

    @Test("Settings reads the palette licences and the third-party notices from the bundle")
    func bundledNotices() {
        #expect(VerdiResources.text(named: "PaletteLicenses", withExtension: "txt")?.contains("MIT License") == true)
        let notices = VerdiResources.text(named: "THIRD_PARTY_NOTICES", withExtension: "md")
        #expect(notices?.hasPrefix("# Third-party notices") == true)
        #expect(notices?.contains("Copyright (c) 2015 Sentry") == true)
        #expect(VerdiResources.text(named: "NoSuchFile", withExtension: "txt") == nil)
    }
    private let sample = """
    # Verdi features

    Everything the app does today.
    Second intro line.

    ## Browsing

    - **PR browser** -- Lists pull requests.
    - **Saved queries** — Reopen a query from the sidebar.
    - Plain bullet without a bold name is ignored
    Some plain text under a section is ignored too.

    ## Reviewing
    - **Live progress**: Streamed narration.
    - **Broken bullet without closing bold
    """

    @Test("Parses title, introduction, sections and bullets")
    func parsesStructure() {
        let catalog = FeatureCatalog.parse(markdown: sample)
        #expect(catalog.title == "Verdi features")
        #expect(catalog.introduction == "Everything the app does today.\nSecond intro line.")
        #expect(catalog.sections.map(\.title) == ["Browsing", "Reviewing"])
        #expect(catalog.featureCount == 3)
    }

    @Test("Accepts double hyphen, em dash and colon separators")
    func separators() {
        let catalog = FeatureCatalog.parse(markdown: sample)
        let browsing = catalog.sections[0].features
        #expect(browsing[0] == CatalogFeature(name: "PR browser", summary: "Lists pull requests."))
        #expect(browsing[1] == CatalogFeature(name: "Saved queries", summary: "Reopen a query from the sidebar."))
        #expect(catalog.sections[1].features == [CatalogFeature(name: "Live progress", summary: "Streamed narration.")])
    }

    @Test("Bullets without a bold name are dropped")
    func dropsMalformedBullets() {
        #expect(FeatureCatalog.parseBullet("plain text") == nil)
        #expect(FeatureCatalog.parseBullet("**unterminated") == nil)
        #expect(FeatureCatalog.parseBullet("** ** -- empty name") == nil)
    }

    @Test("Filtering keeps matching features and whole matching sections")
    func filtering() {
        let catalog = FeatureCatalog.parse(markdown: sample)
        #expect(catalog.filtered(by: "").count == 2)
        let sidebar = catalog.filtered(by: "sidebar")
        #expect(sidebar.count == 1)
        #expect(sidebar[0].features.map(\.name) == ["Saved queries"])
        // A section title match keeps every feature of that section
        #expect(catalog.filtered(by: "reviewing")[0].features.count == 1)
        #expect(catalog.filtered(by: "nothing here").isEmpty)
    }

    @Test("FEATURES.md is bundled and lists every settings area")
    func bundledCatalog() throws {
        let catalog = try #require(FeatureCatalog.bundled(), "FEATURES.md must be added to the shared module as a resource")
        #expect(catalog.featureCount >= 40)
        let titles = catalog.sections.map(\.title)
        #expect(titles.contains("Browsing pull requests"))
        #expect(titles.contains("Running a review"))
        #expect(titles.contains("Watching for PRs that need you"))
        // Every bullet parsed, none silently dropped for a formatting slip
        let markdown = try String(contentsOf: try #require(VerdiResources.bundle.url(forResource: "FEATURES", withExtension: "md")), encoding: .utf8)
        let bulletCount = markdown.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }.count
        #expect(bulletCount == catalog.featureCount)
    }

    /// The inventory is the app's own answer to "what does this do", shown in About. A feature
    /// that ships without a bullet is invisible there, so the ones added most recently are named.
    @Test("The inventory names the per-repository identity features")
    func inventoryNamesRecentFeatures() throws {
        let catalog = try #require(FeatureCatalog.bundled())
        let names = catalog.sections.flatMap { $0.features.map(\.name) }
        for expected in [
            "A GitHub identity per repository",
            "Confidence beside severity",
            "Since review diff",
            "Reviews cannot change your gh account",
            "First-run setup",
            "Effort where it matters",
            "Per-agent models",
            "Review configurations",
        ] {
            #expect(names.contains(expected), "FEATURES.md has no bullet named \(expected)")
        }
    }

    @Test("The bullets that changed describe what the app now does")
    func changedBulletsAreCurrent() throws {
        let catalog = try #require(FeatureCatalog.bundled())
        let features = Dictionary(
            catalog.sections.flatMap { $0.features }.map { ($0.name, $0.summary) },
            uniquingKeysWith: { first, _ in first }
        )

        // Named configurations own effort; explicit narrower overrides remain supported.
        let effort = try #require(features["Effort where it matters"])
        for level in ["low", "balanced", "high"] {
            #expect(effort.lowercased().contains(level))
        }
        #expect(effort.contains("configuration"))
        #expect(effort.contains("repository"))

        // Models are provider-specific rather than accidentally shared
        let models = try #require(features["Per-agent models"])
        #expect(models.lowercased().contains("provider"))
        #expect(models.lowercased().contains("cli default"))
    }

    @Test("Settings search matches pane titles and common setting terms")
    func settingsSearch() {
        #expect(SettingsPane.watch.matches(search: "duty weekdays"))
        #expect(SettingsPane.general.matches(search: "palette"))
        #expect(SettingsPane.review.matches(search: "budgets"))
        #expect(SettingsPane.general.matches(search: "github token"))
        #expect(!SettingsPane.general.matches(search: "duty weekdays"))
        #expect(SettingsPane.about.matches(search: ""))
    }
}
