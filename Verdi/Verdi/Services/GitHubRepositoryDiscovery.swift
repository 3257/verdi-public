import Foundation

/// A repository one of my teams has access to, as a candidate for the configured list
struct DiscoveredRepository: Identifiable, Equatable, Sendable {
    /// "owner/name"
    let fullName: String
    /// Teams (as "org/slug") through which it is reachable
    var teams: [String]
    var isArchived: Bool

    var id: String { fullName.lowercased() }
    var owner: String { String(fullName.split(separator: "/").first ?? "") }
    var name: String { String(fullName.split(separator: "/").dropFirst().joined(separator: "/")) }
}

/// Lists the repositories behind the signed-in account's teams so they can be added in one go.
/// Read-only: nothing here changes the configured repositories.
enum GitHubRepositoryDiscovery {
    /// Repositories of every team in the identity, merged by name and sorted; nil when gh is unavailable
    static func discover(identity: GitHubIdentity) async -> [DiscoveredRepository]? {
        guard !identity.teams.isEmpty else { return [] }
#if FIXTURE_RUNTIME
        if let fixtureRoot = await MainActor.run(body: { FixtureContext.shared?.fixtureRoot }) {
            // Fixture repository listings live under the disposable UI-test root. An absent seed
            // means no discovered repositories; fixture runs never fall through to a real gh call.
            return fixtureRepositories(identity: identity, root: fixtureRoot)
        }
#endif
        var all: [DiscoveredRepository] = []
        var anySucceeded = false
        for team in identity.teams {
            // One call per team; --paginate follows the Link header
            guard let tsv = await GitHubIdentityStore.runGH([
                "api", "orgs/\(team.organization)/teams/\(team.slug)/repos", "--paginate",
                "--jq", ".[] | [.full_name, .archived] | @tsv"
            ]) else { continue }
            anySucceeded = true
            all.append(contentsOf: parseRepositories(tsv: tsv, team: team.path))
        }
        return anySucceeded ? merge(all) : nil
    }

#if FIXTURE_RUNTIME
    private static func fixtureRepositories(identity: GitHubIdentity, root: URL) -> [DiscoveredRepository] {
        let url = root.appendingPathComponent("team-repositories.json")
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] else {
            return []
        }
        let candidates = identity.teams.flatMap { team in
            (payload[team.path] ?? []).compactMap { item -> DiscoveredRepository? in
                guard let fullName = item["fullName"] as? String, fullName.contains("/") else { return nil }
                return DiscoveredRepository(
                    fullName: fullName,
                    teams: item["teams"] as? [String] ?? [team.path],
                    isArchived: item["isArchived"] as? Bool ?? false)
            }
        }
        return merge(candidates)
    }
#endif

    /// One repository per line: full name and archived flag separated by a tab
    static func parseRepositories(tsv: String, team: String) -> [DiscoveredRepository] {
        tsv.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let fullName = parts.first, fullName.contains("/") else { return nil }
            return DiscoveredRepository(fullName: fullName, teams: [team], isArchived: parts.count > 1 && parts[1] == "true")
        }
    }

    /// Same repository reached through several teams becomes one entry listing all of them
    static func merge(_ repositories: [DiscoveredRepository]) -> [DiscoveredRepository] {
        var byId: [String: DiscoveredRepository] = [:]
        for repo in repositories {
            if var existing = byId[repo.id] {
                existing.teams = Array(Set(existing.teams + repo.teams)).sorted()
                existing.isArchived = existing.isArchived || repo.isArchived
                byId[repo.id] = existing
            } else {
                byId[repo.id] = repo
            }
        }
        return byId.values.sorted { $0.fullName.lowercased() < $1.fullName.lowercased() }
    }
}
