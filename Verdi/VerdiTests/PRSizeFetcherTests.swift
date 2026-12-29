import Testing
import Foundation
@testable import Verdi

@Suite("PR Size Fetcher Tests")
struct PRSizeFetcherTests {

    // MARK: - PRSize Model

    @Test("PRSize totalChangedLines computed correctly")
    func totalChangedLines() {
        let size = PRSize(additions: 150, deletions: 50)
        #expect(size.totalChangedLines == 200)
    }

    @Test("PRSize with zero additions")
    func zeroAdditions() {
        let size = PRSize(additions: 0, deletions: 100)
        #expect(size.totalChangedLines == 100)
    }

    @Test("PRSize with zero deletions")
    func zeroDeletions() {
        let size = PRSize(additions: 100, deletions: 0)
        #expect(size.totalChangedLines == 100)
    }

    @Test("PRSize with zero changes")
    func zeroChanges() {
        let size = PRSize(additions: 0, deletions: 0)
        #expect(size.totalChangedLines == 0)
    }

    // MARK: - Strategy Resolution

    @Test("Auto + small PR → single-pass (not parallel)")
    func autoSmallPR() {
        let size = PRSize(additions: 50, deletions: 30)
        #expect(!PRSizeFetcher.shouldUseParallel(strategy: .auto, prSize: size))
    }

    @Test("Auto + large PR → parallel")
    func autoLargePR() {
        let size = PRSize(additions: 300, deletions: 250)
        #expect(PRSizeFetcher.shouldUseParallel(strategy: .auto, prSize: size))
    }

    @Test("Auto + nil PR size → single-pass (fallback)")
    func autoNilSize() {
        #expect(!PRSizeFetcher.shouldUseParallel(strategy: .auto, prSize: nil))
    }

    @Test("Auto + one above the Standard line → parallel")
    func autoJustAboveStandard() {
        let threshold = ReviewTierThresholds.default.standardMaxLines
        let size = PRSize(additions: threshold + 1, deletions: 0)
        #expect(PRSizeFetcher.shouldUseParallel(strategy: .auto, prSize: size))
    }

    @Test("Auto + exactly at the Standard line → single-pass")
    func autoAtStandard() {
        let threshold = ReviewTierThresholds.default.standardMaxLines
        let size = PRSize(additions: threshold, deletions: 0)
        #expect(!PRSizeFetcher.shouldUseParallel(strategy: .auto, prSize: size))
    }

    @Test("Auto + many files trips parallel even for few lines")
    func autoManyFiles() {
        let size = PRSize(additions: 100, deletions: 20)
        #expect(PRSizeFetcher.shouldUseParallel(strategy: .auto, prSize: size, changedFiles: ReviewTierThresholds.default.largeMinFiles))
    }

    @Test("SinglePass always single regardless of size")
    func singlePassAlwaysSingle() {
        let large = PRSize(additions: 5000, deletions: 3000)
        #expect(!PRSizeFetcher.shouldUseParallel(strategy: .singlePass, prSize: large))

        let small = PRSize(additions: 5, deletions: 3)
        #expect(!PRSizeFetcher.shouldUseParallel(strategy: .singlePass, prSize: small))

        #expect(!PRSizeFetcher.shouldUseParallel(strategy: .singlePass, prSize: nil))
    }

    @Test("ParallelAgents always parallel regardless of size")
    func parallelAlwaysParallel() {
        let small = PRSize(additions: 5, deletions: 3)
        #expect(PRSizeFetcher.shouldUseParallel(strategy: .parallelAgents, prSize: small))

        let large = PRSize(additions: 5000, deletions: 3000)
        #expect(PRSizeFetcher.shouldUseParallel(strategy: .parallelAgents, prSize: large))

        #expect(PRSizeFetcher.shouldUseParallel(strategy: .parallelAgents, prSize: nil))
    }
}

@Suite("Review Tiering", .serialized)
struct ReviewTieringTests {
    let t = ReviewTierThresholds.default
    let all: Set<ReviewFocusArea> = Set(ReviewFocusArea.allCases)
    func model(_ area: ReviewFocusArea) -> String { area == .style ? "sonnet" : "" }

    @Test("Tier boundaries by lines and files")
    func tiers() {
        #expect(ReviewTiering.tier(lines: 120, files: 3, thresholds: t) == .quick)
        #expect(ReviewTiering.tier(lines: 120, files: 6, thresholds: t) == .standard)      // too many files for Quick
        #expect(ReviewTiering.tier(lines: 151, files: 2, thresholds: t) == .standard)
        #expect(ReviewTiering.tier(lines: 500, files: 10, thresholds: t) == .standard)
        #expect(ReviewTiering.tier(lines: 501, files: 10, thresholds: t) == .large)
        #expect(ReviewTiering.tier(lines: 300, files: 16, thresholds: t) == .large)       // files bump
        #expect(ReviewTiering.tier(lines: 1200, files: 20, thresholds: t) == .large)
        #expect(ReviewTiering.tier(lines: 1201, files: 5, thresholds: t) == .extraLarge)
        #expect(ReviewTiering.tier(lines: 400, files: 31, thresholds: t) == .extraLarge)  // files bump
        #expect(ReviewTiering.tier(lines: nil, files: 4, thresholds: t) == .standard)     // unknown size
        #expect(ReviewTiering.tier(lines: nil, files: 40, thresholds: t) == .extraLarge)
    }

    @Test("Strategy overrides size")
    func strategy() {
        #expect(ReviewTiering.tier(strategy: .singlePass, lines: 5000, files: 40, thresholds: t) == .standard)
        #expect(ReviewTiering.tier(strategy: .parallelAgents, lines: 10, files: 1, thresholds: t) == .extraLarge)
        #expect(ReviewTiering.tier(strategy: .auto, lines: 10, files: 1, thresholds: t) == .quick)
    }

    @Test("Large tier forms a deep and a light group from the enabled areas")
    func largeGroups() {
        let groups = ReviewTiering.groups(for: .large, enabledAreas: all, model: model)
        #expect(groups.count == 2)
        #expect(groups[0].lead == .bugs)
        #expect(groups[0].areas == [.bugs, .security, .errorHandling, .performance])
        #expect(groups[0].model == "")
        #expect(groups[1].lead == .style)
        #expect(groups[1].areas == [.style, .testing, .documentation, .simplification])
        #expect(groups[1].model == "sonnet")
        #expect(groups[1].displayName == "Code Style · Test Coverage · Documentation · Simplification")

        // Only deep areas enabled: one group is not parallel, so fall back to a single pass
        let deepOnly = ReviewTiering.groups(for: .large, enabledAreas: [.bugs, .security], model: model)
        #expect(deepOnly.isEmpty)

        // Mixed subset keeps every enabled area exactly once
        let mixed = ReviewTiering.groups(for: .large, enabledAreas: [.security, .documentation, .performance], model: model)
        #expect(mixed.map(\.areas) == [[.security, .performance], [.documentation]])
    }

    @Test("Extra large is one agent per enabled area; single tiers have no groups")
    func otherGroups() {
        let xl = ReviewTiering.groups(for: .extraLarge, enabledAreas: [.bugs, .style, .testing], model: model)
        #expect(xl.map(\.lead) == [.bugs, .style, .testing])
        #expect(xl.allSatisfy { $0.areas == [$0.lead] })
        #expect(ReviewTiering.groups(for: .standard, enabledAreas: all, model: model).isEmpty)
        #expect(ReviewTiering.groups(for: .quick, enabledAreas: all, model: model).isEmpty)
        // A single enabled area never fans out
        #expect(ReviewTiering.groups(for: .extraLarge, enabledAreas: [.bugs], model: model).isEmpty)
    }

    @Test("Plan summary and confirmation line")
    func planAndConfirmation() {
        let plan = ReviewTiering.plan(strategy: .auto, lines: 312, files: 7, enabledAreas: all, thresholds: t, model: model)
        #expect(plan.tier == .standard)
        #expect(plan.agentCount == 1)
        #expect(plan.toolBudget == 10)
        #expect(plan.summary == "Standard plan: 312 lines, 7 files → 1 agent, budget 10 tool calls each")

        let big = ReviewTiering.plan(strategy: .auto, lines: 900, files: 12, enabledAreas: all, thresholds: t, model: model)
        #expect(big.tier == .large && big.agentCount == 2 && big.toolBudget == 10)

        #expect(!ReviewTiering.requiresConfirmation(lines: 2000, thresholds: t))
        #expect(ReviewTiering.requiresConfirmation(lines: 2001, thresholds: t))
        #expect(!ReviewTiering.requiresConfirmation(lines: nil, thresholds: t))
        #expect(ReviewGateError.oversized(lines: 2340, limit: 2000).localizedDescription.contains("2340 changed lines exceed the 2000-line limit"))
    }

    @Test("Budgets are part of the thresholds, reach the plan, and default when missing from old JSON")
    func budgets() throws {
        var custom = ReviewTierThresholds.default
        custom.standardBudget = 6
        let plan = ReviewTiering.plan(strategy: .auto, lines: 300, files: 5, enabledAreas: all, thresholds: custom, model: model)
        #expect(plan.toolBudget == 6)
        #expect(plan.summary.hasSuffix("budget 6 tool calls each"))

        let legacy = Data("""
        {"quickMaxLines":150,"quickMaxFiles":5,"standardMaxLines":400,"largeMaxLines":1200,"largeMinFiles":16,"extraLargeMinFiles":31,"confirmAboveLines":2000}
        """.utf8)
        let decoded = try JSONDecoder().decode(ReviewTierThresholds.self, from: legacy)
        #expect(decoded.standardMaxLines == 400)
        #expect(decoded.standardBudget == 10 && decoded.quickBudget == 4 && decoded.extraLargeBudget == 12)
    }

    @Test("Saved thresholds are clamped to the Settings ranges and kept in tier order")
    func sanitizedThresholds() throws {
        let saved = Data("""
        {"quickMaxLines":5000,"quickMaxFiles":0,"standardMaxLines":60,"largeMaxLines":0,
         "largeMinFiles":40,"extraLargeMinFiles":3,"confirmAboveLines":0,
         "quickBudget":0,"standardBudget":999,"largeBudget":10,"extraLargeBudget":-4}
        """.utf8)
        let decoded = try JSONDecoder().decode(ReviewTierThresholds.self, from: saved)
        #expect(decoded.quickMaxLines == 1000)
        #expect(decoded.quickMaxFiles == 1)
        #expect(decoded.standardMaxLines == 1000, "never below the Quick line")
        #expect(decoded.largeMaxLines == 1000, "never below the Standard line")
        #expect(decoded.largeMinFiles == 40)
        #expect(decoded.extraLargeMinFiles == 40, "never below the Large file count")
        #expect(decoded.confirmAboveLines == 200, "0 would make every review ask and every batch skip")
        #expect(decoded.quickBudget == 1 && decoded.standardBudget == 50 && decoded.extraLargeBudget == 1)
        #expect(!ReviewTiering.requiresConfirmation(lines: 150, thresholds: decoded))
        #expect(ReviewTierThresholds.default.sanitized() == .default)
    }

    @Test("Thresholds round-trip through UserDefaults and reset")
    func persistence() {
        let original = ReviewTierSettings.thresholds
        defer { ReviewTierSettings.thresholds = original }
        var custom = ReviewTierThresholds.default
        custom.confirmAboveLines = 3000
        ReviewTierSettings.thresholds = custom
        #expect(ReviewTierSettings.thresholds.confirmAboveLines == 3000)
        ReviewTierSettings.reset()
        #expect(ReviewTierSettings.thresholds == .default)
    }

    // MARK: - Risk paths

    @Test("A risk glob matches a changed file anywhere it names; no globs or no match means no risk")
    func riskPatternMatching() {
        let files = ["App/Auth/TokenStore.swift", "README.md"]
        #expect(ReviewTiering.riskPattern(changedFiles: files, patterns: ["docs/**", "**/Auth/**"]) == "**/Auth/**")
        #expect(ReviewTiering.riskPattern(changedFiles: files, patterns: ["**/*Credential*"]) == nil)
        #expect(ReviewTiering.riskPattern(changedFiles: files, patterns: []) == nil)
        #expect(ReviewTiering.riskPattern(changedFiles: [], patterns: ["**"]) == nil)
    }

    @Test("Risk raises a shallow tier to Large and never lowers a deeper one")
    func riskTierFloor() {
        #expect(ReviewTiering.tierRaisedForRisk(.quick) == .large)
        #expect(ReviewTiering.tierRaisedForRisk(.standard) == .large)
        #expect(ReviewTiering.tierRaisedForRisk(.large) == nil)
        #expect(ReviewTiering.tierRaisedForRisk(.extraLarge) == nil)
    }

    @Test("Risk raises Low and Medium effort to High and leaves higher efforts and the CLI default alone")
    func riskEffortFloor() {
        #expect(ReviewTiering.effortRaisedForRisk("low") == "high")
        #expect(ReviewTiering.effortRaisedForRisk("medium") == "high")
        #expect(ReviewTiering.effortRaisedForRisk("high") == nil)
        #expect(ReviewTiering.effortRaisedForRisk("xhigh") == nil)
        #expect(ReviewTiering.effortRaisedForRisk("max") == nil)
        #expect(ReviewTiering.effortRaisedForRisk(ReviewEffortSettings.inherit) == nil)
    }

    @Test("A forced Large tier on a one-agent configuration runs the deep and light groups")
    func riskRaisedPlanFansOut() {
        let raised = ReviewTiering.plan(strategy: .quickPass, lines: 5, files: 1, enabledAreas: all, thresholds: t,
                                        model: model, forcedTier: ReviewTiering.tierRaisedForRisk(.quick))
        #expect(raised.tier == .large)
        #expect(raised.groups.contains { $0.areas.contains(.security) })
    }

    @Test("Risk paths round-trip, count as guidance, and a repository saved without them still decodes")
    func riskPathsStorage() throws {
        var guidance = RepositoryReviewGuidance()
        guidance.riskPaths = ["**/Auth/**"]
        #expect(!guidance.isEmpty)
        var repo = ConfiguredRepository(displayName: "R", owner: "o", repoName: "r")
        repo.reviewGuidance = guidance
        let back = try JSONDecoder().decode(ConfiguredRepository.self, from: try JSONEncoder().encode(repo))
        #expect(back.reviewGuidance?.riskPaths == ["**/Auth/**"])

        let legacy = Data(#"{"instructions":"Be brief","files":[]}"#.utf8)
        #expect(try JSONDecoder().decode(RepositoryReviewGuidance.self, from: legacy).riskPaths == nil)
    }

    @Test("The will-run line says when a repository's risk paths can make a review deeper")
    func riskPathsInRunSummary() {
        let provider = PRReviewProviderRegistry.make(type: .claudeCode)
        func line(_ hasRiskPaths: Bool) -> String {
            ReviewRunSummary.make(preset: BuiltInPresets.defaultPreset, provider: .claudeCode, providerName: "Claude Code",
                                  capabilities: provider.capabilities, repositoryEffort: nil, hasRiskPaths: hasRiskPaths).line
        }
        #expect(line(true).hasSuffix(" · deeper on risk paths"))
        #expect(!line(false).contains("risk"))
    }
}
