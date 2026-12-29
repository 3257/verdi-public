import SwiftUI
import Observation

@MainActor
@Observable
final class GitHubViewModel {
    // Query inputs
    /// Empty until a repository is configured and chosen, which a new install has not done yet
    var selectedRepoPath: String = ""

    var ticketPrefix: String = ""  // Empty means "All" - filters PR titles by this prefix
    var timeValue: Int = 2
    var timeUnit: TimeUnit = .weeks
    var prStates: Set<SavedGitHubQuery.QueryState> = []  // Empty means "All"
    var involvement: QueryInvolvement = .needsMe
    var requestedTeamPaths: Set<String> = []  // Empty means "Any team"

    /// Legacy single-state property for compatibility
    /// Converts between Set and single QueryState
    var prState: ParsedQuery.QueryState {
        get {
            if prStates.isEmpty {
                return .all
            } else if prStates.count == 1, let first = prStates.first {
                return first.toQueryState
            } else {
                return .all  // Multiple states - treat as "all" for query execution
            }
        }
        set {
            if newValue == .all {
                prStates = []
            } else {
                prStates = [SavedGitHubQuery.QueryState.from(newValue)]
            }
        }
    }

    // Results
    var isLoading: Bool = false
    var results: [WorkItem] = []
    var errorMessage: String?
    /// Token for the page after the currently loaded rows; nil when the listing is complete.
    private(set) var nextPageToken: String?
    /// A later page is being fetched, so the list shows its "Loading more…" row.
    private(set) var isLoadingMore: Bool = false
    /// Whether the list should offer Load More.
    var canLoadMore: Bool { nextPageToken != nil }
    /// The unfiltered response for the current repository/date/state query. UI filters are
    /// derived from this in memory so changing them never needs another GitHub request.
    private var loadedResults: [WorkItem] = []
    private var filterIdentity: GitHubIdentity?

    // Cache tracking
    var lastFetchedAt: Date?
    private var activeQueryId: String?
    private let cache: QueryResultCache

    /// Bumped by every operation that replaces the result list. An operation that sees a newer
    /// value after an `await` was superseded (another query was selected or run) and must not
    /// publish or cache what it fetched.
    private var requestGeneration = 0
    private var queryTask: Task<Void, Never>?

    typealias PageFetcher = @MainActor (PRQuery) async throws -> PRSearchResult
    typealias IdentityResolver = @MainActor (String) async -> GitHubIdentity?
    private let fetchPage: PageFetcher?
    private let resolveIdentity: IdentityResolver

    /// Human-readable time since last fetch
    var lastFetchedTimeAgo: String? {
        TimeFormatting.relativeTimeAgo(from: lastFetchedAt)
    }

    /// Whether there are cached results available
    var hasCachedResults: Bool {
        (!loadedResults.isEmpty || !results.isEmpty) && lastFetchedAt != nil
    }

    // Detail view state
    var showDetail: Bool = false
    var selectedIndex: Int = 0

    // Saved query tracking
    var activeSavedQuery: SavedGitHubQuery?
    private var originalValues: SavedGitHubQuery.StructuredFields?

    /// Whether the current form values differ from the active saved query
    var isModifiedFromSaved: Bool {
        guard activeSavedQuery != nil, let original = originalValues else { return false }
        return currentStructuredFields != original
    }

    /// Get current form values as StructuredFields for comparison
    var currentStructuredFields: SavedGitHubQuery.StructuredFields {
        return SavedGitHubQuery.StructuredFields(
            repoPath: selectedRepoPath,
            ticketPrefix: ticketPrefix.isEmpty ? nil : ticketPrefix,
            states: prStates,
            timeValue: timeValue,
            timeUnit: timeUnit.rawValue,
            requestedTeamPaths: requestedTeamPaths
        )
    }

    private let credentialStore: CredentialStoreProtocol
    private var configStore: ConfigurationStore

    init(
        credentialStore: CredentialStoreProtocol = CredentialStoreProvider.shared,
        cache: QueryResultCache = .shared,
        configStore: ConfigurationStore = .shared,
        fetchPage: PageFetcher? = nil,
        resolveIdentity: IdentityResolver? = nil
    ) {
        self.credentialStore = credentialStore
        self.cache = cache
        self.configStore = configStore
        self.fetchPage = fetchPage
        self.resolveIdentity = resolveIdentity ?? { await GitHubIdentityStore.currentOrRefresh(repoPath: $0) }
        selectDefaultRepositoryIfNeeded()
    }

    /// Set the configuration store reference (for dependency injection after init)
    func setConfigStore(_ store: ConfigurationStore) {
        self.configStore = store
        // A fresh install has chosen nothing, so start on the first repository there is
        selectDefaultRepositoryIfNeeded()
    }

    func selectDefaultRepositoryIfNeeded() {
        guard selectedRepoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let first = configStore.enabledRepositories.first else { return }
        selectedRepoPath = first.repoPath
        errorMessage = nil
    }

    /// Find the configured repository for the selected repo path
    private var selectedRepository: ConfiguredRepository? {
        configStore.repositories.first { $0.repoPath == selectedRepoPath }
    }

    /// Run a query operation as the only one in flight. Starting another cancels this one, and
    /// the request generation discards anything the cancelled operation still returns.
    func startQueryTask(_ operation: @escaping @MainActor () async -> Void) {
        queryTask?.cancel()
        queryTask = Task { await operation() }
    }

    private func beginRequest() -> Int {
        requestGeneration += 1
        isLoadingMore = false
        return requestGeneration
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == requestGeneration
    }

    // MARK: - Saved Query Support

    /// Apply a saved GitHub query to the view model
    /// Returns true if cached results were loaded, false if a fetch is needed
    @discardableResult
    func applySavedQuery(_ query: SavedGitHubQuery) async -> Bool {
        // Show loading indicator immediately to avoid UI delay
        isLoading = true
        errorMessage = nil

        activeSavedQuery = query
        activeQueryId = query.id.uuidString

        selectedRepoPath = query.repoPath
        selectDefaultRepositoryIfNeeded()
        ticketPrefix = query.ticketPrefix ?? ""
        timeValue = query.timeValue
        timeUnit = TimeUnit(rawValue: query.timeUnit) ?? .weeks
        prStates = query.states
        involvement = query.involvement
        requestedTeamPaths = query.requestedTeamPaths

        // Store original values for modification tracking
        originalValues = SavedGitHubQuery.StructuredFields(
            repoPath: query.repoPath,
            ticketPrefix: query.ticketPrefix,
            states: query.states,
            timeValue: query.timeValue,
            timeUnit: query.timeUnit,
            requestedTeamPaths: query.requestedTeamPaths
        )

        return await restoreCachedResultsForCurrentQuery()
    }

    /// Restore results for the current saved-query settings without contacting GitHub.
    /// Draft form values are applied before this is called, so the cache key matches them.
    @discardableResult
    func restoreCachedResultsForCurrentQuery() async -> Bool {
        let generation = beginRequest()
        let repoPath = selectedRepoPath
        var cached: CachedQueryResult?
        if let queryId = activeQueryId {
            cached = await cache.getGitHubResults(for: cacheKey(queryId: queryId))
        }
        // A newer request owns the spinner and the list. Report "handled" so this caller does
        // not start a fetch for a query that is no longer selected.
        guard isCurrent(generation) else { return true }
        guard let cached else {
            // A cache miss is not an active request. The caller may fetch next or leave
            // the form ready for an explicit Search; never leave a spinner without work.
            // The previous query's token must not survive into a different query.
            nextPageToken = nil
            isLoading = false
            return false
        }

        let identity = await resolveIdentity(repoPath)
        guard isCurrent(generation) else { return true }
        loadedResults = cached.results
        lastFetchedAt = cached.fetchedAt
        nextPageToken = cached.nextPageToken
        filterIdentity = identity
        applyLoadedResultFilters()
        isLoading = false
        return true
    }

    /// Clear the active saved query
    func clearActiveSavedQuery() {
        activeSavedQuery = nil
        originalValues = nil
    }

    /// Get an updated version of the active saved query with current form values.
    /// Pass the stored query as `base` so name, icon and reminder edits made elsewhere since it
    /// was applied are kept; only the form fields come from this view model.
    func buildUpdatedSavedQuery(base: SavedGitHubQuery? = nil) -> SavedGitHubQuery? {
        guard let active = activeSavedQuery else { return nil }
        var query = base.flatMap { $0.id == active.id ? $0 : nil } ?? active

        query.repoPath = selectedRepoPath
        query.ticketPrefix = ticketPrefix.isEmpty ? nil : ticketPrefix
        query.states = prStates
        query.timeValue = timeValue
        query.timeUnit = timeUnit.rawValue
        query.requestedTeamPaths = requestedTeamPaths
        query.updatedAt = Date()

        return query
    }

    @MainActor
    func executeQuery() async {
        selectDefaultRepositoryIfNeeded()
        let generation = beginRequest()
        let request = currentRequest()
        isLoading = true
        errorMessage = nil
        results = []
        nextPageToken = nil

        do {
            let searchResult = try await fetchSearchResult(request, page: 1)
            guard isCurrent(generation) else { return }
            loadedResults = searchResult.items.map { $0.toWorkItem() }
            nextPageToken = searchResult.nextPageToken
            guard await publishLoadedResults(request, generation: generation) else { return }
        } catch {
            guard isCurrent(generation) else { return }
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    /// Fetch and append the next page of the current query.
    ///
    /// Rows already on screen stay first and the incoming page is merged in, so an overlapping
    /// page from the gh CLI is shown once. Never starts when the listing is complete or another
    /// page is already in flight.
    @MainActor
    func loadMore() async {
        guard let token = nextPageToken, let page = Int(token),
              !isLoadingMore, !isLoading else { return }
        let generation = requestGeneration
        let request = currentRequest()
        isLoadingMore = true
        defer { if isCurrent(generation) { isLoadingMore = false } }

        do {
            let searchResult = try await fetchSearchResult(request, page: page)
            guard isCurrent(generation) else { return }
            let incoming = searchResult.items.map { $0.toWorkItem() }
            loadedResults = PRResultPager.merge(existing: loadedResults, incoming: incoming)
            nextPageToken = searchResult.nextPageToken
            await publishLoadedResults(request, generation: generation)
        } catch {
            guard isCurrent(generation) else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// The remote half of a query, captured when it starts so a later form edit cannot change
    /// what is fetched or which cache entry the response lands in.
    private struct QueryRequest {
        let repoPath: String
        let fetchQuery: ParsedQuery
        let serviceType: GitServiceType
        let cacheKey: String?
    }

    private func currentRequest() -> QueryRequest {
        QueryRequest(
            repoPath: selectedRepoPath,
            fetchQuery: buildFetchQuery(),
            serviceType: selectedRepository?.serviceType ?? .github,
            cacheKey: activeQueryId.map { cacheKey(queryId: $0) }
        )
    }

    /// One transport-neutral fetch for a page of the current query. Each transport interprets
    /// `page` in its own way; the caller only follows the returned token.
    private func fetchSearchResult(_ request: QueryRequest, page: Int) async throws -> PRSearchResult {
        let query = request.fetchQuery
        let serviceType = request.serviceType
        let selectedRepoPath = request.repoPath

        let prQuery = PRQuery(
            repoPath: selectedRepoPath,
            state: query.state.toPRState,
            dateRange: query.dateRange,
            page: page,
            involvement: .any,
            requestedTeamPaths: [],
            requiresReviewMetadata: true
        )
        if let fetchPage {
            return try await fetchPage(prQuery)
        }

        switch serviceType {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): serve PR lists from
        // generated JSON, never touch gh/REST.
        case .github where fixtureContext?.isActive == true:
            return try await FakeGitHostingService(repoPath: selectedRepoPath).listPullRequests(query: prQuery)
#endif
        case .github:
            // Use GitHubServiceComposite which supports both REST API and gh CLI
            let instance = ConfiguredGitHubInstance.default
            let compositeService = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)
            return try await compositeService.listPullRequests(query: prQuery)

        }
    }

    /// Re-derive the visible rows and persist them once a page has arrived.
    /// Returns false when a newer request superseded this one while it waited.
    @discardableResult
    private func publishLoadedResults(_ request: QueryRequest, generation: Int) async -> Bool {
        // The transport result intentionally has no local filters. Keep it intact, then derive
        // visible rows below; this is what makes filter changes immediate and reversible.
        loadedResults = PROverlapComputer.annotate(loadedResults)
        PROverlapIndex.shared.record(loadedResults)
        let identity = await resolveIdentity(request.repoPath)
        guard isCurrent(generation) else { return false }
        filterIdentity = identity
        applyLoadedResultFilters()

        lastFetchedAt = Date()
        if let key = request.cacheKey {
            await cache.setGitHubResults(loadedResults, nextPageToken: nextPageToken, for: key)
        }
        return isCurrent(generation)
    }

    /// Reapply lightweight UI filters to the locally loaded result set. Called from the form as
    /// controls change and after a refresh/cache restore.
    func applyLoadedResultFilters() {
        let flags = FeatureFlags.shared
        let effective = GitHubQueryResultFilter.effectiveOptionalFilters(
            ticketPrefix: ticketPrefix,
            requestedTeamPaths: requestedTeamPaths,
            prefixEnabled: flags.ticketPrefixQueryFilterEnabled,
            teamsEnabled: flags.teamQueryFilterEnabled
        )
        results = GitHubQueryResultFilter.filter(
            loadedResults,
            ticketPrefix: effective.ticketPrefix,
            involvement: involvement,
            requestedTeamPaths: effective.requestedTeamPaths,
            identity: filterIdentity,
            // Two or more states are fetched as all; keep only the chosen ones
            states: prStates.count > 1 ? Set(prStates.map(\.toQueryState)) : []
        )

        if involvement != .any, filterIdentity == nil, !loadedResults.isEmpty {
            errorMessage = "Could not determine your GitHub account, so the involvement filter was not applied."
            let repoPath = selectedRepoPath
            Task { [weak self] in
                let identity = await GitHubIdentityStore.currentOrRefresh(repoPath: repoPath)
                guard let self else { return }
                self.filterIdentity = identity
                self.applyLoadedResultFilters()
            }
        } else if errorMessage == "Could not determine your GitHub account, so the involvement filter was not applied." {
            errorMessage = nil
        }
    }

    private func buildFetchQuery() -> ParsedQuery {
        let now = FixedClock.now
        let calendar = Calendar.current

        let startDate: Date
        switch timeUnit {
        case .days:
            startDate = calendar.date(byAdding: .day, value: -timeValue, to: now)!
        case .weeks:
            startDate = calendar.date(byAdding: .weekOfYear, value: -timeValue, to: now)!
        case .months:
            startDate = calendar.date(byAdding: .month, value: -timeValue, to: now)!
        case .years:
            startDate = calendar.date(byAdding: .year, value: -timeValue, to: now)!
        }

        let dateRange = DateInterval(start: startDate, end: now)
        return ParsedQuery(
            source: .github,
            ticketPrefix: nil,
            dateRange: dateRange,
            state: prState,
            purpose: "PR search",
            rawQuery: "All last \(timeValue) \(timeUnit.rawValue)",
            involvement: .any,
            requestedTeamPaths: []
        )
    }

    /// Cached results are scoped only to their remote source. Local filters deliberately stay out
    /// of this key so one fetched set can be narrowed and restored without another request.
    private func cacheKey(queryId: String) -> String {
        let states = prStates.map(\.rawValue).sorted().joined(separator: ",")
        return [queryId, selectedRepoPath, states, "\(timeValue)", timeUnit.rawValue]
            .joined(separator: "|")
    }
}
