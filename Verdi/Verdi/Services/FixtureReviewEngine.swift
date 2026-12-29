import Foundation

/// Phase 2: fixture-mode short-circuits for the review pipeline.
///
/// Each entry point returns nil when fixture mode is off or no fixture file
/// exists, so production paths stay untouched. When active, canned JSON from
/// `scripts/generate_fixtures.py` drives the real downstream (tier planning,
/// merge, progress UI, stores) without spawning a provider process, `gh`, or git.
enum FixtureReviewEngine {

    // MARK: - File loading

    private static func fixtureFile(repoPath: String, name: String) -> URL? {
        guard let ctx = FixtureContext.shared, ctx.isActive else { return nil }
        let safe = repoPath.replacingOccurrences(of: "/", with: "__")
        return ctx.fixtureRoot.appendingPathComponent("github").appendingPathComponent(safe).appendingPathComponent(name)
    }

    private static func loadJSON(_ url: URL?) -> [String: Any]? {
        guard let url, let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    // MARK: - Fake review execution (MultiAgentReviewOrchestrator seam)

    struct FakeReviewOutput: Sendable {
        let markdown: String
        let toolCalls: [(name: String, summary: String)]
        let usage: ReviewUsage
        let sessionId: String
        let model: String
    }

    static func fakeReviewOutput(repoPath: String, prNumber: String) -> FakeReviewOutput? {
        guard let number = Int(prNumber),
              let json = loadJSON(fixtureFile(repoPath: repoPath, name: "review-output-\(number).json")),
              let markdown = json["markdown"] as? String else { return nil }
        let calls = (json["toolCalls"] as? [[String: String]] ?? []).map {
            (name: $0["name"] ?? "Read", summary: $0["summary"] ?? "")
        }
        var usage = ReviewUsage()
        if let u = json["usage"] as? [String: Any] {
            usage.costUSD = u["costUSD"] as? Double ?? 0
            usage.inputTokens = u["inputTokens"] as? Int ?? 0
            usage.outputTokens = u["outputTokens"] as? Int ?? 0
            usage.durationMs = u["durationMs"] as? Int ?? 0
            usage.turns = u["turns"] as? Int ?? 0
            usage.models = u["models"] as? [String] ?? []
        }
        return FakeReviewOutput(
            markdown: markdown,
            toolCalls: calls,
            usage: usage,
            sessionId: json["sessionId"] as? String ?? "fake-sess-\(number)",
            model: json["model"] as? String ?? ""
        )
    }

    /// Emits a single-pass fake review through the normal progress channel and
    /// returns the result the orchestrator would have assembled. The caller
    /// passes the already-computed `plan` so tier/model/budget behavior stays real.
    static func runFakeReview(
        prNumber: String,
        repoPath: String,
        plan: ReviewPlan,
        model: String,
        onEvent: @Sendable @escaping (ReviewProgressEvent) -> Void
    ) -> ReviewRunResult? {
        guard let fake = fakeReviewOutput(repoPath: repoPath, prNumber: prNumber) else { return nil }
        FixtureEvidence.record("provider.start", ["repo": repoPath, "pr": prNumber, "tier": plan.tier.rawValue])
        onEvent(.phase(.singlePass))
        onEvent(.log("Fake provider review (fixture mode, no process spawned)"))
        onEvent(.session(id: fake.sessionId, workingDirectory: nil))
        FixtureEvidence.record("provider.session", ["session": fake.sessionId])
        for call in fake.toolCalls {
            let toolCall = ReviewToolCall(name: call.name, summary: call.summary)
            onEvent(.toolCall(nil, toolCall))
            FixtureEvidence.record("provider.toolCall", ["tool": call.name, "summary": call.summary])
        }
        onEvent(.output(fake.markdown))
        onEvent(.usage(nil, fake.usage))
        FixtureEvidence.record("provider.usage", [
            "costUSD": String(fake.usage.costUSD),
            "tokens": String(fake.usage.inputTokens + fake.usage.outputTokens),
            "turns": String(fake.usage.turns)
        ])
        let context = ReviewAgentContext(
            label: "Single agent", leadArea: nil, model: model,
            sessionId: fake.sessionId, summary: "Fake fixture review"
        )
        FixtureEvidence.record("review.output", ["repo": repoPath, "pr": prNumber, "bytes": String(fake.markdown.utf8.count)])
        return ReviewRunResult(output: fake.markdown, agentContexts: [context], plan: plan)
    }

    // MARK: - Fake PR summary (GitHubService.fetchPRSummary seam)

    static func fakePRSummary(repoPath: String, prNumber: String) -> GitHubService.PRSummary? {
        guard let number = Int(prNumber),
              let json = loadJSON(fixtureFile(repoPath: repoPath, name: "pr-\(number).json")),
              let title = json["title"] as? String else { return nil }
        let author = (json["author"] as? [String: Any])?["login"] as? String ?? ""
        return GitHubService.PRSummary(title: title, author: author, headSha: json["headRefOid"] as? String)
    }

    // MARK: - Fake readiness (PRReadinessChecker seam)

    static func fakeReadiness(repoPath: String, prNumber: String) -> PRReadinessReport? {
        guard let number = Int(prNumber),
              let json = loadJSON(fixtureFile(repoPath: repoPath, name: "readiness-\(number).json")),
              let rawIssues = json["issues"] as? [[String: String]] else { return nil }
        let issues = rawIssues.compactMap { dict -> PRReadinessIssue? in
            guard let kindRaw = dict["kind"],
                  let kind = PRReadinessIssue.Kind(rawValue: kindRaw),
                  let detail = dict["detail"] else { return nil }
            return PRReadinessIssue(kind: kind, detail: detail)
        }
        FixtureEvidence.record("readiness.check", [
            "repo": repoPath, "pr": prNumber,
            "ready": issues.isEmpty ? "true" : "false",
            "issues": String(issues.count)
        ])
        return PRReadinessReport(issues: issues)
    }

    // MARK: - Fake delta (DeltaDiff.fromGitHub seam)

    static func fakeDeltaDiff(repoPath: String, prNumber: String) -> String? {
        // fromGitHub receives SHAs, not a PR number; match the single canned delta
        // whose previousSha equals the seed SHA when possible, else fall back to pr-1.
        guard let ctx = FixtureContext.shared, ctx.isActive else { return nil }
        let safe = repoPath.replacingOccurrences(of: "/", with: "__")
        let dir = ctx.fixtureRoot.appendingPathComponent("github").appendingPathComponent(safe)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        let candidates = files.filter { $0.hasPrefix("delta-") && $0.hasSuffix(".json") }.sorted()
        for file in candidates {
            let url = dir.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let diff = json["diff"] as? String, !diff.isEmpty else { continue }
            if (json["previousSha"] as? String) == prNumber {
                FixtureEvidence.record("delta.compute", ["repo": repoPath, "file": file, "matchedSha": "true"])
                return diff
            }
        }
        // Fallback: first delta file (fixture PRs share one shape)
        if let first = candidates.first,
           let data = try? Data(contentsOf: dir.appendingPathComponent(first)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let diff = json["diff"] as? String {
            FixtureEvidence.record("delta.compute", ["repo": repoPath, "file": first, "matchedSha": "false"])
            return diff
        }
        return nil
    }

    // MARK: - Fake investigation (HeadlessPRReview.investigate seam)

    static func fakeInvestigation(repoPath: String, prNumber: String) -> FindingInvestigation? {
        guard let number = Int(prNumber),
              let json = loadJSON(fixtureFile(repoPath: repoPath, name: "investigation-\(number).json")),
              let verdictRaw = json["verdict"] as? String,
              let verdict = InvestigationVerdict(rawValue: verdictRaw),
              let summary = json["summary"] as? String,
              let evidence = json["evidence"] as? String else { return nil }
        var usage: ReviewUsage?
        if let u = json["usage"] as? [String: Any] {
            usage = ReviewUsage()
            usage?.costUSD = u["costUSD"] as? Double ?? 0
            usage?.inputTokens = u["inputTokens"] as? Int ?? 0
            usage?.outputTokens = u["outputTokens"] as? Int ?? 0
            usage?.turns = u["turns"] as? Int ?? 0
            usage?.models = u["models"] as? [String] ?? []
        }
        FixtureEvidence.record("investigation.run", [
            "repo": repoPath, "pr": prNumber,
            "verdict": verdictRaw,
            "resumed": (json["resumedSession"] as? Bool) == true ? "true" : "false"
        ])
        return FindingInvestigation(
            recommendationId: UUID(),
            externalCommentId: nil,
            verdict: verdict,
            summary: summary,
            evidence: evidence,
            fix: json["fix"] as? String,
            usage: usage,
            sessionId: json["sessionId"] as? String,
            model: json["model"] as? String ?? "",
            resumedSession: json["resumedSession"] as? Bool ?? false,
            createdAt: FixedClock.date()
        )
    }
}
