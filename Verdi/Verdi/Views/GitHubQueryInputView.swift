import SwiftUI

// MARK: - GitHub Query Input

struct GitHubQueryInputView: View {
    @Bindable var viewModel: GitHubViewModel
    @Bindable var configStore: ConfigurationStore
    var showTimeRange = true
    var showTicketPrefix = true
    @State private var featureFlags = FeatureFlags.shared

    /// Repository options from ConfigurationStore
    /// Ensures the current selection is always included to avoid SwiftUI picker warnings
    private var repositoryOptions: [(path: String, display: String)] {
        var options = configStore.enabledRepositories.map { ($0.repoPath, $0.displayName) }

        // Ensure current selection is in the list (handles edge cases like loading order)
        let currentPath = viewModel.selectedRepoPath
        if !currentPath.isEmpty && !options.contains(where: { $0.0 == currentPath }) {
            // Check if there's a disabled repo with this path
            if let repo = configStore.repositories.first(where: { $0.repoPath == currentPath }) {
                options.insert((repo.repoPath, "\(repo.displayName) (disabled)"), at: 0)
            } else {
                // Unknown repo - show path as display name
                options.insert((currentPath, currentPath), at: 0)
            }
        }

        return options
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Repository picker
            VStack(alignment: .leading, spacing: 4) {
                Text("Repository")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                Picker("Repository", selection: $viewModel.selectedRepoPath) {
                    if viewModel.selectedRepoPath.isEmpty {
                        Text("No enabled repositories").tag("")
                    }
                    ForEach(repositoryOptions, id: \.path) { option in
                        Text(option.display).tag(option.path)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            if showTicketPrefix && featureFlags.ticketPrefixQueryFilterEnabled {
                // Legacy title filter, kept available for specialized repositories.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ticket Prefix (optional)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    TextField("e.g. PROJ, TEAM", text: $viewModel.ticketPrefix)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if showTimeRange {
                // Time range
                VStack(alignment: .leading, spacing: 4) {
                    Text("Time Range")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("Last")
                        TextField("", value: $viewModel.timeValue, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 45)
                        Picker("", selection: $viewModel.timeUnit) {
                            Text("days").tag(TimeUnit.days)
                            Text("weeks").tag(TimeUnit.weeks)
                            Text("months").tag(TimeUnit.months)
                            Text("years").tag(TimeUnit.years)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                }
            }

            // PR State filter
            VStack(alignment: .leading, spacing: 4) {
                Text("PR State")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                StateChips(options: SavedGitHubQuery.QueryState.chipOptions, selection: $viewModel.prStates,
                           accessibilityPrefix: "query")
            }

            // Involvement
            VStack(alignment: .leading, spacing: 4) {
                Text("Involvement")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                AppSegmentedControl(
                    options: QueryInvolvement.allCases,
                    selection: involvementBinding,
                    label: { $0.rawValue },
                    accessibilityPrefix: "involvement"
                )
                .accessibilityLabel("Involvement")
                .help(viewModel.involvement.help)
            }

            if featureFlags.teamQueryFilterEnabled && viewModel.involvement == .team {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Team Review Request")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    GitHubTeamFilterPicker(selection: $viewModel.requestedTeamPaths)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }


            Divider()

            // Search/Refresh button with cache indicator
            HStack {
                if viewModel.isLoading {
                    AppLoadingStatus()
                } else if viewModel.hasCachedResults {
                    // Show refresh button when we have cached results
                    ExpandableIconButton("Refresh", systemImage: "arrow.clockwise", isPrimary: true) {
                        viewModel.startQueryTask { await viewModel.executeQuery() }
                    }
                } else {
                    ExpandableIconButton("Search", systemImage: "magnifyingglass", isPrimary: true) {
                        viewModel.startQueryTask { await viewModel.executeQuery() }
                    }
                }

                Spacer()

                // Show last fetched time and result count
                if let timeAgo = viewModel.lastFetchedTimeAgo {
                    Text("Fetched \(timeAgo)")
                        .foregroundStyle(.tertiary)
                        .font(AppTypography.font(.caption2))
                }

                if !viewModel.results.isEmpty {
                    Text("• \(viewModel.results.count) PRs")
                        .foregroundStyle(.secondary)
                        .font(AppTypography.font(.caption))
                }
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .foregroundStyle(Color.appError)
                    .font(AppTypography.font(.caption))
                    .lineLimit(3)
            }
        }
        .accessibilityIdentifier("query-controls")
        .task { viewModel.selectDefaultRepositoryIfNeeded() }
        .onChange(of: configStore.enabledRepositories.map(\.repoPath)) { _, _ in
            viewModel.selectDefaultRepositoryIfNeeded()
        }
        .onChange(of: viewModel.ticketPrefix) { _, _ in
            viewModel.applyLoadedResultFilters()
        }
        .onChange(of: viewModel.involvement) { _, _ in
            viewModel.applyLoadedResultFilters()
        }
        .onChange(of: viewModel.requestedTeamPaths) { _, _ in
            viewModel.applyLoadedResultFilters()
        }
    }

    private var involvementBinding: Binding<QueryInvolvement> {
        Binding(
            get: { viewModel.involvement },
            set: { value in
                withAnimation(.easeInOut(duration: 0.2)) {
                    viewModel.involvement = value
                }
            }
        )
    }
}
