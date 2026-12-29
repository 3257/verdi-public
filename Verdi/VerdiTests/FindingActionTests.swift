import Testing
@testable import Verdi

@Suite("Finding action catalog")
struct FindingActionTests {
    @Test("Every action has its own symbol and its own key")
    func uniqueSymbolsAndKeys() {
        let actions = FindingAction.allCases
        #expect(Set(actions.map(\.systemImage)).count == actions.count)
        #expect(Set(actions.map(\.key)).count == actions.count)
    }

    @Test("No action looks like a status: severity, confidence, type, verdict or a GitHub thread")
    func actionsDoNotReuseStatusSymbols() {
        let statuses = Set(RecommendationSeverity.allCases.map(\.icon))
            .union(RecommendationConfidence.allCases.map(\.icon))
            .union(RecommendationType.allCases.map(\.icon))
            .union([InvestigationVerdict.confirmed, .refuted, .needsHuman].map(\.icon))
            .union(["bubble.left.and.text.bubble.right"])
        for action in FindingAction.allCases {
            #expect(!statuses.contains(action.systemImage), "\(action) uses status symbol \(action.systemImage)")
        }
    }

    @Test("Confidence is one symbol at three levels, never a verdict's seal")
    func confidenceLevels() {
        #expect(RecommendationConfidence.high.icon == RecommendationConfidence.low.icon)
        #expect(RecommendationConfidence.high.iconLevel == 1)
        #expect((RecommendationConfidence.low.iconLevel ?? 1) < (RecommendationConfidence.medium.iconLevel ?? 0))
        let seals = Set([InvestigationVerdict.confirmed, .refuted, .needsHuman].map(\.icon))
        #expect(RecommendationConfidence.allCases.allSatisfy { !seals.contains($0.icon) })
        #expect(!seals.contains(RecommendationType.testing.icon))
    }

    @Test("Only Delete is destructive")
    func destructive() {
        #expect(FindingAction.allCases.filter(\.isDestructive) == [.delete])
    }

    @Test("A set offers only what has a handler, grouped in order, and Investigate says when it runs again")
    @MainActor
    func actionSet() {
        var set = FindingActionSet(hasInvestigation: true)
        var performed: [FindingAction] = []
        set[.investigate] = { performed.append(.investigate) }
        set[.ask] = { performed.append(.ask) }
        set[.delete] = { performed.append(.delete) }
        set[.openInDiff] = { performed.append(.openInDiff) }

        #expect(!set.offers(.edit))
        #expect(set.groups(of: [.investigate, .ask, .edit, .delete, .openInDiff])
                == [[.investigate, .ask], [.delete], [.openInDiff]])
        #expect(set.title(for: .investigate) == "Investigate Again")
        #expect(set.title(for: .ask) == "Ask")
        set.perform(.ask)
        set.perform(.edit)
        #expect(performed == [.ask])
    }
}
