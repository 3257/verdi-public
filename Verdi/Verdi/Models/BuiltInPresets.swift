import Foundation

/// Built-in review presets with stable UUIDs
enum BuiltInPresets {
    // Stable UUIDs for built-in presets (never change these)
    static let defaultID = UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")!
    /// The former High configuration keeps its ID so repository and saved choices still resolve.
    static let thoroughID = UUID(uuidString: "B2C3D4E5-F6A7-8901-BCDE-F12345678901")!
    static let deepID = thoroughID
    static let quickID = UUID(uuidString: "C3D4E5F6-A7B8-9012-CDEF-123456789012")!
    static let securityID = UUID(uuidString: "D4E5F6A7-B8C9-0123-DEF1-234567890123")!
    static let exhaustiveID = UUID(uuidString: "E5F6A7B8-C9D0-1234-EF12-345678901234")!

    /// IDs of all built-in presets
    static let allIDs: Set<UUID> = [defaultID, deepID, exhaustiveID, quickID, securityID]

    /// Shared base template with placeholders for all presets
    private static let standardTemplate = """
        Review this GitHub PR and provide a comprehensive code review.
        PR URL: {url}

        REVIEW GUIDELINES:
        1. First, fetch and READ the actual PR diff and changed files before making any observations
        2. Be ACCURATE - only report issues you can verify by reading the actual code
        3. Do NOT guess at typos or issues - if you report a typo, quote the exact misspelled text
        4. Verify line numbers match where issues actually appear in the diff

        {focus_areas}

        {custom_instructions}

        After your review, provide structured recommendations.
        {recommendation_format}
        {feedback}
        """

    /// Extended template for thorough reviews
    private static let thoroughTemplate = """
        Review this GitHub PR and provide an exhaustive, systematic code review.
        PR URL: {url}

        REVIEW APPROACH:
        1. First, fetch and READ the actual PR diff and changed files
        2. Understand the PURPOSE of the PR before reviewing individual changes
        3. Review each file systematically - do not skip files
        4. Be ACCURATE - only report issues you can verify by reading the actual code
        5. Only include recommendations with confidence >= 80%
        6. Do NOT guess at typos or issues - if you report a typo, quote the exact misspelled text

        {focus_areas}

        {custom_instructions}

        After your review, provide structured recommendations.
        {recommendation_format}
        {feedback}
        """

    /// Minimal template for quick reviews
    private static let quickTemplate = """
        Review this GitHub PR for CRITICAL issues only. Skip style, documentation, and minor concerns.
        PR URL: {url}

        REVIEW GUIDELINES:
        1. First, fetch and READ the actual PR diff and changed files
        2. Focus ONLY on bugs, security vulnerabilities, and missing error handling
        3. Be ACCURATE - only report issues you can verify by reading the actual code
        4. Skip style, naming, documentation, and minor issues entirely
        5. Do NOT guess at typos or issues - if you report a typo, quote the exact misspelled text

        {focus_areas}

        {custom_instructions}

        After your review, provide structured recommendations.
        {recommendation_format}
        {feedback}
        """

    /// Security-focused template
    private static let securityTemplate = """
        Review this GitHub PR with a SECURITY-FIRST mindset.
        PR URL: {url}

        SECURITY REVIEW APPROACH:
        1. First, fetch and READ the actual PR diff and changed files
        2. Map trust boundaries - where does external data enter the system?
        3. Check OWASP top 10 categories against the changes
        4. Review authentication and authorization logic
        5. Check cryptographic usage and secret handling
        6. Consider exploitation scenarios for any vulnerabilities found
        7. Be ACCURATE - only report issues you can verify by reading the actual code
        8. Do NOT guess at typos or issues - if you report a typo, quote the exact misspelled text

        {focus_areas}

        {custom_instructions}

        After your review, provide structured recommendations.
        {recommendation_format}
        {feedback}
        """

    // MARK: - Preset Definitions

    static let defaultPreset = ReviewPreset(
        id: defaultID,
        name: "Balanced",
        description: "One medium-effort reviewer for bugs, security, error handling, performance, and meaningful test gaps",
        isBuiltIn: true,
        basePromptTemplate: standardTemplate,
        enabledFocusAreas: [.bugs, .security, .errorHandling, .performance, .testing],
        customInstructions: "",
        reviewStrategy: .singlePass,
        effort: "medium",
        tierThresholds: .default,
        singlePassModel: "opus",
        providerSinglePassModels: [PRReviewProviderType.codex.rawValue: "gpt-6-sol"],
        createdAt: Date(timeIntervalSinceReferenceDate: 0),
        updatedAt: Date(timeIntervalSinceReferenceDate: 0)
    )

    static let deepPreset = ReviewPreset(
        id: deepID,
        name: "Deep",
        description: "Two high-effort reviewers split correctness and security from performance, tests, and maintainability",
        isBuiltIn: true,
        basePromptTemplate: thoroughTemplate,
        enabledFocusAreas: Set(ReviewFocusArea.allCases),
        customInstructions: "",
        reviewStrategy: .twoAgents,
        effort: "high",
        tierThresholds: .default,
        agentModels: [ReviewFocusArea.bugs.rawValue: "fable", ReviewFocusArea.performance.rawValue: "sonnet"],
        singlePassModel: "fable",
        providerAgentModels: [PRReviewProviderType.codex.rawValue: [
            ReviewFocusArea.bugs.rawValue: "gpt-6-astra",
            ReviewFocusArea.performance.rawValue: "gpt-6-sol"
        ]],
        providerSinglePassModels: [PRReviewProviderType.codex.rawValue: "gpt-6-astra"],
        createdAt: Date(timeIntervalSinceReferenceDate: 0),
        updatedAt: Date(timeIntervalSinceReferenceDate: 0)
    )

    /// Compatibility name for callers that still refer to the former High configuration.
    static let thoroughPreset = deepPreset

    static let exhaustivePreset = ReviewPreset(
        id: exhaustiveID,
        name: "Exhaustive",
        description: "Four high-effort reviewers cover every focus area in distinct groups",
        isBuiltIn: true,
        basePromptTemplate: thoroughTemplate,
        enabledFocusAreas: Set(ReviewFocusArea.allCases),
        customInstructions: "",
        reviewStrategy: .fourAgents,
        effort: "high",
        tierThresholds: .default,
        agentModels: [
            ReviewFocusArea.bugs.rawValue: "fable",
            ReviewFocusArea.security.rawValue: "fable",
            ReviewFocusArea.performance.rawValue: "opus",
            ReviewFocusArea.style.rawValue: "sonnet"
        ],
        singlePassModel: "fable",
        providerAgentModels: [PRReviewProviderType.codex.rawValue: [
            ReviewFocusArea.bugs.rawValue: "gpt-6-astra",
            ReviewFocusArea.security.rawValue: "gpt-6-astra",
            ReviewFocusArea.performance.rawValue: "gpt-6-sol",
            ReviewFocusArea.style.rawValue: "gpt-6-luna"
        ]],
        providerSinglePassModels: [PRReviewProviderType.codex.rawValue: "gpt-6-astra"],
        createdAt: Date(timeIntervalSinceReferenceDate: 0),
        updatedAt: Date(timeIntervalSinceReferenceDate: 0)
    )

    static let quickPreset = ReviewPreset(
        id: quickID,
        name: "Quick",
        description: "Fast review focused on critical bugs, security, and error handling only",
        isBuiltIn: true,
        basePromptTemplate: quickTemplate,
        enabledFocusAreas: [.bugs, .security, .errorHandling],
        customInstructions: "",
        reviewStrategy: .quickPass,
        effort: "low",
        tierThresholds: .default,
        singlePassModel: "sonnet",
        providerSinglePassModels: [PRReviewProviderType.codex.rawValue: "gpt-6-sol"],
        createdAt: Date(timeIntervalSinceReferenceDate: 0),
        updatedAt: Date(timeIntervalSinceReferenceDate: 0)
    )

    static let securityPreset = ReviewPreset(
        id: securityID,
        name: "Security",
        description: "Security-focused review with OWASP checks and trust boundary analysis",
        isBuiltIn: true,
        basePromptTemplate: securityTemplate,
        enabledFocusAreas: [.security, .errorHandling, .bugs],
        customInstructions: "",
        reviewStrategy: .singlePass,
        effort: "high",
        tierThresholds: .default,
        singlePassModel: "opus",
        providerSinglePassModels: [PRReviewProviderType.codex.rawValue: "gpt-6-astra"],
        createdAt: Date(timeIntervalSinceReferenceDate: 0),
        updatedAt: Date(timeIntervalSinceReferenceDate: 0)
    )

    /// All built-in presets in display order
    static let all: [ReviewPreset] = [quickPreset, defaultPreset, deepPreset, exhaustivePreset, securityPreset]
}
