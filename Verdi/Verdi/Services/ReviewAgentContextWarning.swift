import Foundation

/// What the selected provider does with the Agent Context choices, shown before a review runs
enum ReviewAgentContextWarning {
    static func text(for provider: any PRReviewProvider, configuration: ReviewAgentContextConfiguration) -> String? {
        let resolved = provider.resolvedAgentContext(configuration)
        if let issue = (provider as? any CLIReviewProvider)?.agentContextValidationIssue(for: resolved.configuration),
           let description = issue.errorDescription {
            return "\(provider.type.displayName) reviews fail with these choices. \(description)"
        }
        guard resolved.warning != nil else { return nil }
        return "\(provider.type.displayName) always loads repository and personal instructions, whatever is chosen here."
    }
}
