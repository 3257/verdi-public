import Foundation

// MARK: - Review Focus Area

/// Areas of focus for PR reviews, each contributing specific instructions to the review prompt
enum ReviewFocusArea: String, Codable, CaseIterable, Identifiable, Sendable {
    case bugs
    case security
    case performance
    case style
    case testing
    case errorHandling
    case documentation
    case simplification

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bugs: "Bugs & Logic"
        case .security: "Security"
        case .performance: "Performance"
        case .style: "Code Style"
        case .testing: "Test Coverage"
        case .errorHandling: "Error Handling"
        case .documentation: "Documentation"
        case .simplification: "Simplification"
        }
    }

    var icon: String {
        switch self {
        case .bugs: "ladybug.fill"
        case .security: "lock.shield.fill"
        case .performance: "gauge.high"
        case .style: "paintbrush.fill"
        case .testing: "checkmark.seal.fill"
        case .errorHandling: "exclamationmark.triangle.fill"
        case .documentation: "doc.text.fill"
        case .simplification: "scissors"
        }
    }

    /// Scope boundary guidance telling the agent which other agents handle overlapping concerns.
    /// Used in parallel multi-agent review to reduce duplicate findings.
    var scopeBoundaries: String {
        switch self {
        case .bugs:
            """
            SCOPE BOUNDARIES:
            - Performance bottlenecks or algorithmic complexity → Performance agent
            - Security vulnerabilities → Security agent
            - Missing error propagation or empty catch blocks → Error Handling agent
            - Code style, naming, or formatting issues → Code Style agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: this may also have performance implications" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .security:
            """
            SCOPE BOUNDARIES:
            - Logic errors or nil handling that don't have security impact → Bugs agent
            - Performance implications of security measures → Performance agent
            - Error messages that leak internal info are YOUR concern (security)
            - Missing error handling in non-security code → Error Handling agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: this also introduces a logic error" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .performance:
            """
            SCOPE BOUNDARIES:
            - Retain cycles and memory leaks are YOUR concern (performance/memory)
            - Race conditions causing crashes → Bugs agent (you handle main-thread blocking)
            - Security implications of caching → Security agent
            - Code style issues in performance-critical code → Code Style agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: this race condition may also cause crashes" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .style:
            """
            SCOPE BOUNDARIES:
            - Actual logic errors in poorly-named code → Bugs agent
            - Security implications of confusing naming → Security agent
            - Performance implications of code organization → Performance agent
            - Missing documentation → Documentation agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: this naming issue may mask a logic error" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .testing:
            """
            SCOPE BOUNDARIES:
            - Actual bugs found in production code → Bugs agent (you focus on test coverage)
            - Security testing gaps → Security agent
            - Performance testing needs → Performance agent
            - Test code style → Code Style agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: the untested path also has a potential bug" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .errorHandling:
            """
            SCOPE BOUNDARIES:
            - Force unwraps in error-handling code paths are YOUR concern
            - Force unwraps in non-error code causing crashes → Bugs agent
            - Security implications of error exposure → Security agent
            - Performance impact of error handling strategy → Performance agent
            - Error handling code style → Code Style agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: this empty catch may also cause a crash in production" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .documentation:
            """
            SCOPE BOUNDARIES:
            - Incorrect code that happens to be documented → Bugs agent
            - Security-sensitive undocumented behavior → Security agent
            - Undocumented performance characteristics → Performance agent
            - Code readability without documentation → Code Style agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: the undocumented side effect may be a bug" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        case .simplification:
            """
            SCOPE BOUNDARIES:
            - Bugs in duplicated code → Bugs agent (you flag the duplication itself)
            - Security risks from complexity → Security agent
            - Performance improvements from simplification → Performance agent
            - Style improvements from simplification → Code Style agent

            If you notice an issue that ALSO touches another agent's area, still report it \
            for YOUR area, but add a note in your comment like: \
            "Note: simplifying this would also fix a performance issue" — the consolidation \
            process will use these notes to merge overlapping findings.
            """
        }
    }

    /// Prompt instructions injected when this focus area is enabled
    var promptInstructions: String {
        switch self {
        case .bugs:
            """
            - Check for logic errors, off-by-one mistakes, and incorrect conditions
            - Look for nil/optional handling issues and potential crashes
            - Identify race conditions and thread-safety problems
            - Flag unhandled edge cases and boundary conditions
            """
        case .security:
            """
            - Check for injection vulnerabilities (SQL, command, XSS)
            - Look for hardcoded secrets, API keys, or credentials
            - Verify input validation and sanitization
            - Review authentication and authorization checks
            - Release safety: flag removed feature flags or kill switches that leave new behaviour unguarded for all users
            - Shared mutable state: globals or singletons written near newly introduced concurrency; check the ordering against tasks that read them
            """
        case .performance:
            """
            - Identify memory leaks and retain cycles
            - Look for N+1 query patterns and unnecessary allocations
            - Flag work done on the main thread that should be async
            - Check for algorithmic complexity issues
            """
        case .style:
            """
            - Review naming conventions and consistency
            - Check formatting and code organization
            - Verify proper access control levels
            - Flag violations of project coding conventions
            """
        case .testing:
            """
            - Identify missing test coverage for new functionality
            - Look for weak or incomplete assertions
            - Flag untested edge cases and error paths
            - Check that tests are meaningful, not just for coverage
            """
        case .errorHandling:
            """
            - Look for swallowed errors and empty catch blocks
            - Flag force unwraps and force try without justification
            - Check for missing failure paths and error propagation
            - Verify errors provide useful diagnostic information
            """
        case .documentation:
            """
            - Identify missing documentation for public APIs
            - Flag outdated or incorrect comments
            - Check that complex logic has explanatory comments
            - Look for undocumented assumptions or side effects
            """
        case .simplification:
            """
            - Look for duplicated code that could be extracted
            - Identify dead code and unused declarations
            - Suggest standard library alternatives to custom implementations
            - Flag over-engineered solutions that could be simplified
            """
        }
    }
}

// MARK: - Review Strategy

/// Strategy for how the review is executed
enum ReviewStrategy: String, Codable, CaseIterable, Identifiable {
    /// Size-based: single-pass for small PRs, parallel agents for large PRs
    case auto
    /// One agent with the smallest tool budget
    case quickPass
    /// Always use a single agent for the full review
    case singlePass
    /// Two agents with correctness and maintainability responsibilities
    case twoAgents
    /// Four grouped agents covering every enabled area
    case fourAgents
    /// Always fan out to one agent per enabled focus area
    case parallelAgents

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: "Auto"
        case .quickPass: "Quick Pass"
        case .singlePass: "Single Pass"
        case .twoAgents: "Two Agents"
        case .fourAgents: "Four Agents"
        case .parallelAgents: "One per Area"
        }
    }

    var description: String {
        switch self {
        case .auto: "Automatically chooses based on PR size"
        case .quickPass: "One agent with the Quick tool budget"
        case .singlePass: "One agent reviews all focus areas"
        case .twoAgents: "Correctness and security in one group, performance and maintainability in another"
        case .fourAgents: "Four focused groups cover correctness, security, performance and tests, and maintainability"
        case .parallelAgents: "One agent per focus area, run in parallel"
        }
    }
}

// MARK: - Review Preset

/// Provider and focus-area identifiers stay typed in Swift while retaining the existing
/// `[providerRawValue: [focusRawValue: model]]` JSON shape for saved presets.
struct ProviderAgentModelOverrides: Codable, Equatable {
    private var storage: [String: [String: String]]

    init(rawValue: [String: [String: String]] = [:]) {
        storage = rawValue
    }

    var rawValue: [String: [String: String]] { storage }
    var isEmpty: Bool { storage.isEmpty }

    subscript(provider: PRReviewProviderType, area: ReviewFocusArea) -> String? {
        get { storage[provider.rawValue]?[area.rawValue] }
        set {
            var models = storage[provider.rawValue] ?? [:]
            models[area.rawValue] = newValue
            if models.isEmpty { storage.removeValue(forKey: provider.rawValue) }
            else { storage[provider.rawValue] = models }
        }
    }

    func models(for provider: PRReviewProviderType) -> [ReviewFocusArea: String] {
        (storage[provider.rawValue] ?? [:]).reduce(into: [:]) { result, item in
            if let area = ReviewFocusArea(rawValue: item.key) { result[area] = item.value }
        }
    }

    init(from decoder: Decoder) throws {
        storage = try [String: [String: String]](from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try storage.encode(to: encoder)
    }
}

/// A named configuration for PR reviews with toggleable focus areas and custom instructions
struct ReviewPreset: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var description: String
    var isBuiltIn: Bool
    var basePromptTemplate: String
    var enabledFocusAreas: Set<ReviewFocusArea>
    var customInstructions: String
    var reviewStrategy: ReviewStrategy
    /// Reasoning effort for reviews run under this preset. nil falls through to the size-based
    /// plan's matching Claude effort, so an untouched preset keeps the normal review behaviour.
    var effort: String?
    /// Size thresholds and tool-call budgets that belong to this named configuration. nil is
    /// reserved for legacy data and is filled from the former app-wide values during migration.
    var tierThresholds: ReviewTierThresholds?
    /// Models per focus area, keyed by `ReviewFocusArea.rawValue`. Sparse on purpose: an area
    /// the preset does not name keeps the app's default for it, so a preset can raise the
    /// reasoning areas without dragging the cheap ones up with them.
    var agentModels: [String: String]
    /// Model for the single agent that reviews a small pull request. nil follows the app setting.
    var singlePassModel: String?
    /// Non-Claude provider overrides, keyed by `PRReviewProviderType.rawValue`. Legacy fields
    /// above remain Claude's values so existing presets decode and behave exactly as before.
    var providerAgentModels: ProviderAgentModelOverrides
    var providerSinglePassModels: [String: String]
    let createdAt: Date
    var updatedAt: Date

    // MARK: - Custom Codable (backward compatibility)

    private enum CodingKeys: String, CodingKey {
        case id, name, description, isBuiltIn, basePromptTemplate
        case enabledFocusAreas, customInstructions, reviewStrategy
        case effort, tierThresholds, agentModels, singlePassModel, providerAgentModels, providerSinglePassModels
        case createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decode(String.self, forKey: .description)
        isBuiltIn = try container.decode(Bool.self, forKey: .isBuiltIn)
        basePromptTemplate = try container.decode(String.self, forKey: .basePromptTemplate)
        enabledFocusAreas = try container.decode(Set<ReviewFocusArea>.self, forKey: .enabledFocusAreas)
        customInstructions = try container.decode(String.self, forKey: .customInstructions)
        reviewStrategy = try container.decodeIfPresent(ReviewStrategy.self, forKey: .reviewStrategy) ?? .auto
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
        tierThresholds = try container.decodeIfPresent(ReviewTierThresholds.self, forKey: .tierThresholds)
        agentModels = try container.decodeIfPresent([String: String].self, forKey: .agentModels) ?? [:]
        singlePassModel = try container.decodeIfPresent(String.self, forKey: .singlePassModel)
        providerAgentModels = try container.decodeIfPresent(ProviderAgentModelOverrides.self, forKey: .providerAgentModels) ?? ProviderAgentModelOverrides()
        providerSinglePassModels = try container.decodeIfPresent([String: String].self, forKey: .providerSinglePassModels) ?? [:]
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    init(
        id: UUID,
        name: String,
        description: String,
        isBuiltIn: Bool,
        basePromptTemplate: String,
        enabledFocusAreas: Set<ReviewFocusArea>,
        customInstructions: String,
        reviewStrategy: ReviewStrategy = .auto,
        effort: String? = nil,
        tierThresholds: ReviewTierThresholds? = nil,
        agentModels: [String: String] = [:],
        singlePassModel: String? = nil,
        providerAgentModels: [String: [String: String]] = [:],
        providerSinglePassModels: [String: String] = [:],
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.isBuiltIn = isBuiltIn
        self.basePromptTemplate = basePromptTemplate
        self.enabledFocusAreas = enabledFocusAreas
        self.customInstructions = customInstructions
        self.reviewStrategy = reviewStrategy
        self.effort = effort
        self.tierThresholds = tierThresholds
        self.agentModels = agentModels
        self.singlePassModel = singlePassModel
        self.providerAgentModels = ProviderAgentModelOverrides(rawValue: providerAgentModels)
        self.providerSinglePassModels = providerSinglePassModels
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Create a duplicate of this preset with a new identity
    func duplicate(name: String) -> ReviewPreset {
        ReviewPreset(
            id: UUID(),
            name: name,
            description: description,
            isBuiltIn: false,
            basePromptTemplate: basePromptTemplate,
            enabledFocusAreas: enabledFocusAreas,
            customInstructions: customInstructions,
            reviewStrategy: reviewStrategy,
            effort: effort,
            tierThresholds: tierThresholds,
            agentModels: agentModels,
            singlePassModel: singlePassModel,
            providerAgentModels: providerAgentModels.rawValue,
            providerSinglePassModels: providerSinglePassModels,
            createdAt: Date(),
            updatedAt: Date()
        )
    }
}

extension ReviewPreset {
    /// The model for one focus area: this preset's choice when it names one, else the app's
    /// default for that area. Injected into `ReviewTiering.groups(for:enabledAreas:model:)`.
    func model(for area: ReviewFocusArea, provider: PRReviewProviderType = .claudeCode) -> String {
        ownModel(for: area, provider: provider) ?? ReviewModelSettings.model(for: area, provider: provider)
    }

    /// The model for the single agent that reviews a small pull request.
    func resolvedSinglePassModel(for provider: PRReviewProviderType = .claudeCode) -> String {
        ownSinglePassModel(for: provider) ?? ReviewModelSettings.singlePassModel(for: provider)
    }

    /// The focus area's model this preset names itself, or nil when it uses the app default.
    func ownModel(for area: ReviewFocusArea, provider: PRReviewProviderType) -> String? {
        provider == .claudeCode ? agentModels[area.rawValue] : providerAgentModels[provider, area]
    }

    /// The single-pass model this preset names itself, or nil when it uses the app default.
    func ownSinglePassModel(for provider: PRReviewProviderType) -> String? {
        provider == .claudeCode ? singlePassModel : providerSinglePassModels[provider.rawValue]
    }

    /// Compatibility shorthand for callers that intentionally mean the legacy Claude setting.
    @available(*, deprecated, message: "Use resolvedSinglePassModel(for:) to select a provider explicitly")
    var resolvedSinglePassModel: String { resolvedSinglePassModel(for: .claudeCode) }

    var claudeSinglePassModel: String { resolvedSinglePassModel(for: .claudeCode) }

    /// Whether this preset says anything about models, for the summary line in settings.
    var overridesModels: Bool {
        !agentModels.isEmpty || singlePassModel != nil || !providerAgentModels.isEmpty || !providerSinglePassModels.isEmpty
    }

    var resolvedTierThresholds: ReviewTierThresholds {
        tierThresholds ?? ReviewTierSettings.thresholds
    }
}
