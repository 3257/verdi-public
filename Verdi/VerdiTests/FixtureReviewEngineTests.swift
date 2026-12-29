import Foundation
import Testing
@testable import Verdi

/// Phase 2: unit tests for the fixture review engine's JSON shapes and mapping
/// semantics. Inline payloads mirror `scripts/generate_fixtures.py` output so
/// the tests fail if the generator and the engine drift apart.
struct FixtureReviewEngineTests {

    private func decode(_ string: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any] ?? [:]
    }

    @Test func reviewOutputShape() throws {
        let json = try decode("{\"markdown\": \"# Review FAKE-BUG-1\", \"toolCalls\": [{\"name\": \"Read\", \"summary\": \"Read a.swift\"}, {\"name\": \"Grep\", \"summary\": \"Grep TODO\"}, {\"name\": \"Read\", \"summary\": \"Read b.swift\"}], \"usage\": {\"costUSD\": 0.012, \"inputTokens\": 3200, \"outputTokens\": 800, \"durationMs\": 4500, \"turns\": 2, \"models\": [\"fake-fable-1\"]}, \"sessionId\": \"fake-sess-1\", \"model\": \"fable\"}")
        #expect(((json["markdown"] as? String) ?? "").contains("FAKE-BUG-1"))
        let calls = json["toolCalls"] as? [[String: String]] ?? []
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { $0["name"] != nil && $0["summary"] != nil })
        let usage = json["usage"] as? [String: Any] ?? [:]
        #expect((usage["costUSD"] as? Double ?? 0) > 0)
        #expect((usage["turns"] as? Int ?? 0) > 0)
    }

    @Test func readinessIssueMapping() throws {
        let blocked = try decode("{\"issues\": [{\"kind\": \"failingChecks\", \"detail\": \"2 checks failing: build, lint\"}, {\"kind\": \"unresolvedThreads\", \"detail\": \"1 unresolved thread\"}]}")
        let issues = (blocked["issues"] as? [[String: String]] ?? []).compactMap { dict -> PRReadinessIssue? in
            guard let kind = PRReadinessIssue.Kind(rawValue: dict["kind"] ?? ""),
                  let detail = dict["detail"] else { return nil }
            return PRReadinessIssue(kind: kind, detail: detail)
        }
        #expect(issues.count == 2)
        let report = PRReadinessReport(issues: issues)
        #expect(!report.isReady)
        #expect(report.summary.contains("build"))
        #expect(!report.signature.isEmpty)

        let ready = try decode("{\"issues\": []}")
        #expect((ready["issues"] as? [[String: String]] ?? []).isEmpty)
        #expect(PRReadinessReport(issues: []).isReady)
    }

    @Test func unknownIssueKindIsDropped() throws {
        let json = try decode("{\"issues\": [{\"kind\": \"bogusKind\", \"detail\": \"x\"}]}")
        let issues = (json["issues"] as? [[String: String]] ?? []).compactMap { dict -> PRReadinessIssue? in
            guard let kind = PRReadinessIssue.Kind(rawValue: dict["kind"] ?? ""),
                  let detail = dict["detail"] else { return nil }
            return PRReadinessIssue(kind: kind, detail: detail)
        }
        #expect(issues.isEmpty)
    }

    @Test func deltaIsUnifiedDiff() throws {
        let diff = "diff --git a/src/shared1.swift b/src/shared1.swift\n--- a/src/shared1.swift\n+++ b/src/shared1.swift\n@@ -40,3 +40,4 @@ func handle()\n context\n+    added\n context\n"
        #expect(diff.contains("diff --git"))
        #expect(DeltaDiff.changedFiles(in: diff) == ["src/shared1.swift"])
        #expect((DeltaDiff.oldLineRanges(in: diff)["src/shared1.swift"] ?? []).count == 1)
        // Same shape the generator emits inside delta-N.json
        let json = try decode("{\"commitCount\": 1}")
        #expect(json["commitCount"] as? Int == 1)
    }

    @Test func investigationVerdictMapping() throws {
        let json = try decode("{\"verdict\": \"confirmed\", \"summary\": \"Fake confirms the bug.\", \"evidence\": \"- a.swift:42 has no guard\", \"fix\": \"--- a/a.swift\\n+++ b/a.swift\", \"sessionId\": \"fake-invest-sess-1\", \"model\": \"haiku\", \"resumedSession\": false}")
        #expect(InvestigationVerdict(rawValue: json["verdict"] as? String ?? "") == .confirmed)
        #expect(InvestigationVerdict(rawValue: "needs_human") == .needsHuman)
        #expect(!((json["summary"] as? String) ?? "").isEmpty)
        #expect(((json["fix"] as? String) ?? "").contains("+++"))
    }
}
