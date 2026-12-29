import Foundation

/// Adds the failing tests that Bitrise reports to the failed optional checks of a review.
/// GitHub's check run carries no test output, so the build page's own API is the only source.
enum BitriseFailureLookup {
    struct Outcome: Sendable {
        var checks: [NonBlockingCheck]
        /// One line per check that could not be read. Never contains the token or a link.
        var logLines: [String]
    }

    /// Returns `checks` unchanged when the integration is off, no token is saved, or no failed
    /// check links a Bitrise build. Lookups run concurrently, one per build. A failed lookup
    /// leaves its check as it was and adds a log line.
    static func attachFailures(
        to checks: [NonBlockingCheck],
        isEnabled: Bool,
        token: String?,
        clientFactory: @Sendable (String) -> BitriseClient = { BitriseClient(token: $0) }
    ) async -> Outcome {
        guard isEnabled, let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            return Outcome(checks: checks, logLines: [])
        }
        let builds = Set(checks.compactMap { check in
            check.kind == .failing ? check.url.flatMap(BitriseBuildReference.init(urlString:)) : nil
        })
        guard !builds.isEmpty else { return Outcome(checks: checks, logLines: []) }

        let client = clientFactory(token)
        let results = await withTaskGroup(of: (BitriseBuildReference, LookupResult)?.self) { group in
            for build in builds {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return (build, await lookup(build, with: client))
                }
            }
            var collected: [BitriseBuildReference: LookupResult] = [:]
            for await item in group {
                if let item { collected[item.0] = item.1 }
            }
            return collected
        }

        var enriched = checks
        var logLines: [String] = []
        for index in enriched.indices where enriched[index].kind == .failing {
            guard let build = enriched[index].url.flatMap(BitriseBuildReference.init(urlString:)),
                  let result = results[build] else { continue }
            enriched[index].failures = result.lines
            if let error = result.error {
                logLines.append("Bitrise failures unavailable for \(enriched[index].name): \(error.reason)")
            } else if result.lines.isEmpty {
                logLines.append("Bitrise lists no failed tests or steps for \(enriched[index].name)")
            }
        }
        return Outcome(checks: enriched, logLines: logLines)
    }

    /// Failed tests first; the failed steps when the build has no test report or no failed test;
    /// the build log tail when the steps say nothing beyond an exit status. An error after some
    /// lines were found keeps those lines and is reported next to them.
    private static func lookup(_ build: BitriseBuildReference, with client: BitriseClient) async -> LookupResult {
        do {
            let tests = try await client.failedTests(for: build)
            if !tests.isEmpty { return LookupResult(lines: tests) }
        } catch let error as BitriseClientError {
            if error == .unauthorized { return LookupResult(lines: [], error: error) }
        } catch {
            return LookupResult(lines: [], error: .transport)
        }

        let steps: [BitriseClient.FailedStep]
        do {
            steps = try await client.failedStepDetails(for: build)
        } catch let error as BitriseClientError {
            return LookupResult(lines: [], error: error)
        } catch {
            return LookupResult(lines: [], error: .transport)
        }
        let stepLines = steps.map(\.line)
        if !steps.isEmpty, !steps.allSatisfy(\.hasOnlyGenericError) { return LookupResult(lines: stepLines) }

        do {
            let tail = try await client.failedLogLines(for: build)
            return LookupResult(lines: tail.isEmpty ? stepLines : tail)
        } catch let error as BitriseClientError {
            return LookupResult(lines: stepLines, error: error)
        } catch {
            return LookupResult(lines: stepLines, error: .transport)
        }
    }

    private struct LookupResult: Sendable {
        var lines: [String]
        var error: BitriseClientError?
    }
}
