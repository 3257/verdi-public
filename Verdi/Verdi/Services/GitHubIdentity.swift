import Foundation

// MARK: - Identity

/// One GitHub team the signed-in account belongs to
struct GitHubTeam: Codable, Equatable, Hashable, Sendable {
    /// Organisation login, e.g. "acme-inc"
    let organization: String
    /// Slug used in review requests, e.g. "ios-reviewers"
    let slug: String
    /// Display name as GitHub shows it
    let name: String

    /// "org/slug", the form review requests and team pages use
    var path: String { "\(organization)/\(slug)" }
}

/// How a team is named where a person picks one.
///
/// Two organisations can share both a team slug and a display name. A duplicated name is qualified
/// with its organisation so the rows stay distinct and a selection can never be ambiguous.
enum TeamFilterLabel {
    static func label(for path: String, in teams: [GitHubTeam]) -> String {
        guard let team = teams.first(where: { $0.path.caseInsensitiveCompare(path) == .orderedSame }) else {
            return path.split(separator: "/").last.map(String.init) ?? path
        }
        let duplicateName = teams.contains {
            $0.path.caseInsensitiveCompare(path) != .orderedSame
                && $0.name.caseInsensitiveCompare(team.name) == .orderedSame
        }
        return duplicateName ? "\(team.name) (\(team.organization))" : team.name
    }
}

/// Who the GitHub CLI is logged in as, plus the teams that can be asked to review on their behalf
struct GitHubIdentity: Codable, Equatable, Sendable {
    let login: String
    /// Team slugs without the organisation prefix, e.g. "ios-reviewers"
    let teamSlugs: [String]
    let fetchedAt: Date
    /// Teams with their organisation; empty for identities cached before this field existed
    var teams: [GitHubTeam] = []

    init(login: String, teamSlugs: [String], fetchedAt: Date, teams: [GitHubTeam] = []) {
        self.login = login
        self.teamSlugs = teamSlugs
        self.fetchedAt = fetchedAt
        self.teams = teams
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        login = try c.decode(String.self, forKey: .login)
        teamSlugs = try c.decode([String].self, forKey: .teamSlugs)
        fetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
        teams = try c.decodeIfPresent([GitHubTeam].self, forKey: .teams) ?? []
    }

    /// Organisations the teams span; more than one means slugs alone are ambiguous in the UI
    var organizations: [String] { Array(Set(teams.map(\.organization))).sorted() }

    /// Whether a review request names this person, or one of the teams in `teams`.
    /// Requests arrive as a user login or a team slug, sometimes prefixed "org/".
    /// `teams` defaults to the slugs chosen in Settings → Watch; pass a set to decide explicitly.
    func matchesReviewRequest(_ request: String, teams: Set<String>? = nil) -> Bool {
        let value = request.lowercased()
        if value == login.lowercased() { return true }
        let chosen = teams ?? NeedsMeSettings.selectedTeams(for: self)
        guard !chosen.isEmpty else { return false }
        let slug = value.split(separator: "/").last.map(String.init) ?? value
        let chosenMatch = chosen.contains(value) || chosen.contains(slug)
            || (!value.contains("/") && chosen.contains { $0.split(separator: "/").last.map(String.init) == slug })
        return chosenMatch
            && teamSlugs.contains { $0.lowercased() == slug }
    }
}

/// How "needs me" is decided: always by name and assignment, plus review requests sent to the
/// teams picked here. Default is no teams: a team request usually means "someone on the team".
enum NeedsMeSettings {
    private static let selectedTeamsKey = "needsMe.selectedTeams"
    private static let repositorySelectionsKey = "needsMe.selectedTeamsByRepository"
    /// The on/off switch this replaced; honoured once as "all teams" until a choice is saved
    private static let legacyAllTeamsKey = "needsMe.includeTeamRequests"

    /// Team slugs (lowercase, no org prefix) whose review requests count as needing me.
    /// nil means nothing has been chosen yet, so the legacy switch decides.
    static var storedSelection: Set<String>? {
        get { (UserDefaults.standard.array(forKey: selectedTeamsKey) as? [String]).map { Set($0.map { $0.lowercased() }) } }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.sorted(), forKey: selectedTeamsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: selectedTeamsKey)
            }
        }
    }

    private static var repositorySelections: [String: Set<String>] {
        get {
            let stored = UserDefaults.standard.dictionary(forKey: repositorySelectionsKey) as? [String: [String]] ?? [:]
            return Dictionary(uniqueKeysWithValues: stored.map { ($0.key.lowercased(), Set($0.value.map { $0.lowercased() })) })
        }
        set {
            UserDefaults.standard.set(
                Dictionary(uniqueKeysWithValues: newValue.map { ($0.key, $0.value.sorted()) }),
                forKey: repositorySelectionsKey
            )
        }
    }

    /// The teams that count, limited to teams the identity is actually in
    static func selectedTeams(for identity: GitHubIdentity) -> Set<String> {
        let mine = Set(identity.teamSlugs.map { $0.lowercased() })
        if let stored = storedSelection { return stored.intersection(mine) }
        // No explicit choice yet: the old switch meant every team or none
        return UserDefaults.standard.bool(forKey: legacyAllTeamsKey) ? mine : []
    }

    /// Team paths whose review requests count for one repository. A missing per-repository
    /// choice inherits the old app-wide selection until the user first saves repository choices.
    static func selectedTeams(for identity: GitHubIdentity, repoPath: String?) -> Set<String> {
        guard let repoPath, !repoPath.isEmpty else { return selectedTeams(for: identity) }
        let path = repoPath.lowercased()
        let all = repositorySelections
        if let selected = all[path] {
            return validSelections(selected, for: identity)
        }
        if !all.isEmpty { return [] }
        return validSelections(selectedTeams(for: identity), for: identity)
    }

    static func setSelected(_ slug: String, _ selected: Bool, identity: GitHubIdentity) {
        var teams = selectedTeams(for: identity)
        if selected { teams.insert(slug.lowercased()) } else { teams.remove(slug.lowercased()) }
        storedSelection = teams
    }

    static func setSelected(_ teamPath: String, _ selected: Bool, identity: GitHubIdentity, repoPath: String) {
        let key = repoPath.lowercased()
        var teams = repositorySelections[key] ?? validSelections(selectedTeams(for: identity), for: identity)
        if selected { teams.insert(teamPath.lowercased()) } else { teams.remove(teamPath.lowercased()) }
        setSelected(teams, identity: identity, repoPath: repoPath)
    }

    static func setSelected(_ teamPaths: Set<String>, identity: GitHubIdentity, repoPath: String) {
        var selections = repositorySelections
        selections[repoPath.lowercased()] = validSelections(teamPaths, for: identity)
        repositorySelections = selections
        // Once repository-scoped settings are explicitly saved, the legacy global value must not
        // leak into repositories whose own choices are still empty.
        storedSelection = nil
        UserDefaults.standard.removeObject(forKey: legacyAllTeamsKey)
    }

    static func migrateLegacySelection(
        to repositoryTeams: [String: [GitHubTeam]],
        identities: [String: GitHubIdentity]
    ) {
        guard repositorySelections.isEmpty, !repositoryTeams.isEmpty else { return }
        guard repositoryTeams.keys.allSatisfy({ identities[$0] != nil }) else { return }
        let hasLegacyChoice = storedSelection != nil || UserDefaults.standard.bool(forKey: legacyAllTeamsKey)
        guard hasLegacyChoice else { return }
        repositorySelections = Dictionary(uniqueKeysWithValues: repositoryTeams.map { repoPath, availableTeams in
            guard let identity = identities[repoPath] else { return (repoPath.lowercased(), []) }
            let selected = selectedTeams(for: identity)
            let relevant = Set(availableTeams.filter { team in
                selected.contains(team.path.lowercased()) || selected.contains(team.slug.lowercased())
            }.map { $0.path.lowercased() })
            return (repoPath.lowercased(), relevant)
        })
        storedSelection = nil
        UserDefaults.standard.removeObject(forKey: legacyAllTeamsKey)
    }

    private static func validSelections(_ selected: Set<String>, for identity: GitHubIdentity) -> Set<String> {
        let paths = Set(identity.teams.map { $0.path.lowercased() })
        let slugs = Set(identity.teamSlugs.map { $0.lowercased() })
        return Set(selected.filter { paths.contains($0) || slugs.contains($0.split(separator: "/").last.map(String.init) ?? $0) })
    }
}

// MARK: - Store

/// Caches the identity in UserDefaults; refreshed at most once a day, or on demand
enum GitHubIdentityStore {
    private static let key = "github.identity"
    private static let repositoryKeyPrefix = "github.identity.repository."
    static let maxAge: TimeInterval = 24 * 60 * 60

    private static func cacheKey(repoPath: String?) -> String {
        guard let repoPath, !repoPath.isEmpty else { return key }
        return repositoryKeyPrefix + repoPath.lowercased()
    }

    /// Last known identity, regardless of age
    static func current(repoPath: String? = nil) -> GitHubIdentity? {
#if FIXTURE_RUNTIME
        if FixtureContext.shared?.isActive == true {
            guard let data = FixtureContext.githubIdentityData else { return nil }
            return try? JSONDecoder().decode(GitHubIdentity.self, from: data)
        }
#endif
        guard let data = UserDefaults.standard.data(forKey: cacheKey(repoPath: repoPath)) else { return nil }
        return try? JSONDecoder().decode(GitHubIdentity.self, from: data)
    }

    /// Cached identity when fresh, otherwise a refresh; nil when gh is unavailable or logged out
    static func currentOrRefresh(repoPath: String? = nil) async -> GitHubIdentity? {
        if let cached = current(repoPath: repoPath), Date().timeIntervalSince(cached.fetchedAt) < maxAge {
            return cached
        }
        return await refresh(repoPath: repoPath) ?? current(repoPath: repoPath)
    }

    /// Ask gh who we are and which teams we belong to
    static func refresh(repoPath: String? = nil) async -> GitHubIdentity? {
        guard let login = await runGH(["api", "user", "--jq", ".login"], repoPath: repoPath)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !login.isEmpty else { return nil }
        // Teams need read:org; a failure here just means team requests will not match
        let tsv = await runGH(["api", "user/teams", "--paginate", "--jq", ".[] | [.organization.login, .slug, .name] | @tsv"], repoPath: repoPath) ?? ""
        let teams = parseTeams(tsv: tsv)
        let identity = GitHubIdentity(login: login, teamSlugs: Array(Set(teams.map(\.slug))).sorted(), fetchedAt: Date(), teams: teams)
        if let data = try? JSONEncoder().encode(identity) {
            UserDefaults.standard.set(data, forKey: cacheKey(repoPath: repoPath))
        }
        return identity
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// One team per line: organization, slug, name separated by tabs (gh's `@tsv`); sorted by path
    static func parseTeams(tsv: String) -> [GitHubTeam] {
        var seen = Set<String>()
        var teams: [GitHubTeam] = []
        for line in tsv.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            let team = GitHubTeam(organization: parts[0], slug: parts[1], name: parts.count > 2 && !parts[2].isEmpty ? parts[2] : parts[1])
            if seen.insert(team.path.lowercased()).inserted { teams.append(team) }
        }
        return teams.sorted { $0.path.lowercased() < $1.path.lowercased() }
    }

    /// Team choices that can request reviews from this repository and belong to the current user.
    static func repositoryTeams(repoPath: String, identity: GitHubIdentity) async -> [GitHubTeam]? {
        guard let tsv = await runGH([
            "api", "repos/\(repoPath)/teams", "--paginate",
            "--jq", ".[] | [.organization.login, .slug, .name] | @tsv"
        ], repoPath: repoPath) else { return nil }
        let memberships = Set(identity.teams.map { $0.path.lowercased() })
        return parseTeams(tsv: tsv).filter { memberships.contains($0.path.lowercased()) }
    }

    /// Runs gh with the app's GitHub environment and returns stdout on success; shared with repository discovery
    static func runGH(_ arguments: [String], repoPath: String? = nil) async -> String? {
        guard let gh = ExecutableFinder.find("gh") else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = gh
                process.arguments = arguments
                ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
                process.standardInput = FileHandle.nullDevice
                let out = Pipe()
                process.standardOutput = out
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil)
            }
        }
    }
}

// MARK: - Involvement

/// How the signed-in person relates to a PR
enum QueryInvolvement: String, Codable, CaseIterable, Sendable, Identifiable {
    /// No filter
    case any = "Any"
    /// Review requested from me or one of my teams, or assigned to me; not my own PRs; drafts excluded
    case needsMe = "Needs me"
    /// Authored by me
    case mine = "Mine"
    /// Review requests addressed to one or more selected GitHub teams
    case team = "Team"

    var id: String { rawValue }

    var help: String {
        switch self {
        case .any: "All pull requests"
        case .needsMe: "Review requested from you by name or assignment, plus requests to teams selected for that repository in Settings → Watch. Your own PRs and drafts are left out."
        case .mine: "Pull requests you authored"
        case .team: "Pull requests where one of the selected teams is requested to review"
        }
    }

    /// Apply the filter; without an identity nothing can be decided, so everything passes
    static func filter(_ items: [WorkItem], involvement: QueryInvolvement, identity: GitHubIdentity?,
                       teamsByRepository: [String: Set<String>]? = nil) -> [WorkItem] {
        guard involvement != .any, let identity else { return items }
        switch involvement {
        case .any: return items
        case .needsMe: return items.filter { item in
            item.needsReview(from: identity, teams: teamsByRepository.map { $0[item.repoPath ?? ""] ?? [] })
        }
        case .mine: return items.filter { $0.isAuthored(by: identity) }
        case .team: return items
        }
    }
}

// MARK: - Team review requests

/// Applies a saved-query team filter to GitHub review requests.
/// Selections are stored as `org/slug`, while GitHub may return either that path or only `slug`.
enum GitHubTeamReviewFilter {
    static func filter(_ items: [WorkItem], requestedTeamPaths: Set<String>) -> [WorkItem] {
        guard !requestedTeamPaths.isEmpty else { return items }
        return items.filter { item in
            item.reviewRequests.contains { request in
                matches(request, requestedTeamPaths: requestedTeamPaths)
            }
        }
    }

    static func matches(_ request: String, requestedTeamPaths: Set<String>) -> Bool {
        let normalizedRequest = request.lowercased()
        let requestHasOrg = normalizedRequest.contains("/")
        let requestSlug = normalizedRequest.split(separator: "/").last.map(String.init) ?? normalizedRequest

        return requestedTeamPaths.contains { selectedPath in
            let normalizedPath = selectedPath.lowercased()
            if normalizedRequest == normalizedPath { return true }
            let selectedHasOrg = normalizedPath.contains("/")
            let selectedSlug = normalizedPath.split(separator: "/").last.map(String.init) ?? normalizedPath
            // A fully-qualified request names one organisation's team. When the selection is also
            // fully qualified, a different organisation's same-named team must not match; only a
            // bare-slug selection (legacy) or a bare-slug request falls back to slug comparison.
            if requestHasOrg && selectedHasOrg { return false }
            return requestSlug == selectedSlug
        }
    }
}

// MARK: - Query result filters

/// Filters a fetched repository result set without making another GitHub request.
/// Keeping this separate from the transport query lets the UI update as soon as a
/// person changes involvement, requested teams, or the legacy title filter.
enum GitHubQueryResultFilter {
    /// Resolve the optional title-prefix and team filters against their Settings switches.
    ///
    /// Hiding a filter narrows nothing while the saved values stay put, so turning it back on
    /// restores the exact same constraint. Kept pure so that contract is testable without the
    /// app-wide feature-flag singleton.
    static func effectiveOptionalFilters(
        ticketPrefix: String,
        requestedTeamPaths: Set<String>,
        prefixEnabled: Bool,
        teamsEnabled: Bool
    ) -> (ticketPrefix: String?, requestedTeamPaths: Set<String>) {
        (prefixEnabled ? ticketPrefix : nil, teamsEnabled ? requestedTeamPaths : [])
    }

    static func filter(
        _ items: [WorkItem],
        ticketPrefix: String?,
        involvement: QueryInvolvement,
        requestedTeamPaths: Set<String>,
        identity: GitHubIdentity?,
        teamsByRepository: [String: Set<String>]? = nil,
        states: Set<ParsedQuery.QueryState> = []
    ) -> [WorkItem] {
        var filtered = QueryInvolvement.filter(items, involvement: involvement, identity: identity,
                                             teamsByRepository: teamsByRepository)
        if !states.isEmpty {
            // gh reports OPEN, CLOSED or MERGED
            filtered = filtered.filter { item in
                item.status.flatMap { ParsedQuery.QueryState(rawValue: $0.lowercased()) }.map(states.contains) ?? false
            }
        }
        filtered = GitHubTeamReviewFilter.filter(filtered, requestedTeamPaths: requestedTeamPaths)

        guard let prefix = ticketPrefix?.trimmingCharacters(in: .whitespacesAndNewlines), !prefix.isEmpty else {
            return filtered
        }

        if isTicketPrefixPattern(prefix) {
            let escapedPrefix = NSRegularExpression.escapedPattern(for: prefix)
            let pattern = "\\[\(escapedPrefix)-\\d+\\]|\\(\(escapedPrefix)-\\d+\\)|\(escapedPrefix)-\\d+"
            return filtered.filter { $0.title.range(of: pattern, options: .regularExpression) != nil }
        }

        return filtered.filter { $0.title.localizedStandardContains(prefix) }
    }

    private static func isTicketPrefixPattern(_ input: String) -> Bool {
        guard input.count <= 6 else { return false }
        let uppercaseOrNumbers = input.filter { $0.isUppercase || $0.isNumber }.count
        return Double(uppercaseOrNumbers) / Double(input.count) >= 0.8
    }
}

extension WorkItem {
    /// Someone asked this person, or one of their chosen teams, to review; drafts and own PRs do not count
    func needsReview(from identity: GitHubIdentity, teams: Set<String>? = nil) -> Bool {
        guard !isDraft, !isAuthored(by: identity) else { return false }
        if assignees.contains(where: { $0.lowercased() == identity.login.lowercased() }) { return true }
        return reviewRequests.contains { request in
            identity.matchesReviewRequest(
                request,
                teams: teams ?? NeedsMeSettings.selectedTeams(for: identity, repoPath: repoPath)
            )
        }
    }

    func isAuthored(by identity: GitHubIdentity) -> Bool {
        author.lowercased() == identity.login.lowercased()
    }
}
