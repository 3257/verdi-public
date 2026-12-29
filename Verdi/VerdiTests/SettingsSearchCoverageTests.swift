import Testing
import SwiftUI
@testable import Verdi

/// Exhaustive checks for the static Settings search catalog. UI tests exercise navigation and
/// dynamic fixture values; these checks prove every indexed destination and copy string is
/// reachable without opening every pane by hand.
@Suite("Settings Search Coverage")
struct SettingsSearchCoverageTests {

    @Test("Every destination title and keyword can find its own target")
    func everyDestinationTermFindsItsTarget() {
        for item in SettingsSearchItem.all {
            let terms = "\(item.title) \(item.keywords)".split(whereSeparator: \.isWhitespace)
            for term in terms {
                let query = String(term)
                #expect(SettingsSearchItem.results(for: query).contains { $0.id == item.id },
                        "Search term '\(query)' should find \(item.id)")
            }
        }
    }

    @Test("Every generated Settings sentence finds the section that contains it")
    func everyGeneratedSentenceFindsItsSection() {
        let corpus = SettingsSearchCorpus.byAnchor
        #expect(!corpus.isEmpty)

        for (anchor, sentences) in corpus {
            for sentence in sentences {
                let queries = Set(sentence.split(whereSeparator: \.isWhitespace).map(String.init)).union([sentence])
                for query in queries {
                    let results = SettingsSearchItem.results(for: query, bodyTextByAnchor: corpus)
                    #expect(results.contains { $0.anchor == anchor },
                            "Body search should find '\(query)' in \(anchor)")
                }
            }
        }
    }

    @Test("Search scopes reveal matching sections and hide unrelated sections")
    func searchScopesFilterToMatchingSections() {
        #expect(SettingsSearchScope.make(query: "palette", pane: .general).anchors == ["general.appearance"])
        #expect(SettingsSearchScope.make(query: "worktree", pane: .review, reviewPage: .advanced).anchors
            == ["review.worktrees"])
        #expect(SettingsSearchScope.make(query: "worktree", pane: .review, reviewPage: .review).anchors.isEmpty)
        #expect(SettingsSearchScope.make(query: "source of truth", pane: .notes).anchors == ["notes.sync"])
        #expect(SettingsSearchScope.make(query: "git mirror", pane: .notes).anchors == ["notes.sync"])
        #expect(SettingsSearchScope.make(query: "encryption", pane: .notes).anchors
            == ["notes.encryption", "notes.sync"])
        #expect(!SettingsSearchScope.make(query: "   ", pane: .notes).isFiltering)
    }

    @Test("Dynamic row titles and details are searchable and replaced or removed with the data")
    @MainActor
    func dynamicRowSearchTracksCurrentData() {
        let index = SettingsSearchTextIndex()
        let id = UUID()
        index.register("Fixture environment\nCLI, Keychain and network checks are disabled in UI fixtures",
                       id: id, for: "health.checks")
        #expect(SettingsSearchItem.results(for: "fixture", bodyTextByAnchor: index.bodyTextByAnchor)
            .contains { $0.id == "health.checks" })
        #expect(SettingsSearchItem.results(for: "health fixture", bodyTextByAnchor: index.bodyTextByAnchor)
            .contains { $0.id == "health.checks" })
        index.register("Connected to GitHub", id: id, for: "health.checks")
        #expect(SettingsSearchItem.results(for: "fixture", in: .health,
                                           bodyTextByAnchor: index.bodyTextByAnchor).isEmpty)
        index.register("", id: id, for: "health.checks")
        #expect(index.textByAnchorAndID["health.checks"]?.isEmpty == true)
    }

    @Test("Every generated Settings sentence highlights each word in its query")
    @MainActor
    func everyGeneratedSentenceHighlightsItsQuery() {
        for sentences in SettingsSearchCorpus.byAnchor.values {
            for sentence in sentences {
                let terms = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
                let ranges = SettingsSearchableText.matchingRanges(in: sentence, query: sentence)
                let foundTerms = Set(ranges.map { String(sentence[$0]).folding(
                    options: [.caseInsensitive, .diacriticInsensitive], locale: .current
                ) })
                for term in terms {
                    let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    #expect(foundTerms.contains(folded), "Highlighting should find query term '\(term)'")
                }

                let highlighted = SettingsSearchableText.highlightedText(sentence, query: sentence)
                for range in ranges {
                    guard let attributedRange = Range(range, in: highlighted) else {
                        Issue.record("A search highlight range should map to the displayed sentence")
                        continue
                    }
                    #expect(highlighted[attributedRange].backgroundColor != nil,
                            "Every occurrence in '\(sentence)' should be highlighted")
                }
            }
        }
    }
}
