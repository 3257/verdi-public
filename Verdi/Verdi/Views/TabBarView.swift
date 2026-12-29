import SwiftUI

// MARK: - Tab Bar View (Dropdown)

/// Dropdown menu shown in toolbar when sidebar is hidden (Safari-style)
struct TabBarView: View {
    @Binding var selection: SidebarSelection?
    let savedQueries: [SavedQuery]
    let reviewedPRCount: Int
    /// Shown, with In progress and Activity, by the two-column layout, where this menu replaces the sidebar
    var inProgressCount: Int?
    var activityCount: Int?
    var onNewQuery: (() -> Void)?
    @State private var featureFlags = FeatureFlags.shared

    // MARK: - Filtered Collections

    /// Queries with reminders enabled (filtered by feature flags)
    private var reminderQueries: [SavedQuery] {
        savedQueries.filter { query in
            guard query.reminderEnabled else { return false }
            return isQueryEnabled(query)
        }
    }

    /// Queries without reminders (filtered by feature flags)
    private var regularQueries: [SavedQuery] {
        savedQueries.filter { query in
            guard !query.reminderEnabled else { return false }
            return isQueryEnabled(query)
        }
    }

    private func isQueryEnabled(_ query: SavedQuery) -> Bool {
        switch query {
        case .github: return featureFlags.githubEnabled
        }
    }

    // MARK: - Current Selection

    /// The stored version of the selected query; the selection may hold an older value.
    private func current(_ query: SavedQuery) -> SavedQuery {
        savedQueries.first { $0.id == query.id } ?? query
    }

    private var currentIcon: String {
        switch selection {
        case .savedQuery(let query):
            return current(query).icon
        case .reviewedPRs, .reviewedPR:
            return "checkmark.seal.fill"
        case .reviewsInProgress:
            return "hourglass"
        case .watcherActivity:
            return "clock.arrow.circlepath"
        case nil:
            return "questionmark.circle"
        }
    }

    private var currentName: String {
        switch selection {
        case .savedQuery(let query):
            return current(query).name
        case .reviewedPRs:
            return "Reviewed PRs"
        case .reviewedPR(let review):
            return review.shortName
        case .reviewsInProgress:
            return "In progress"
        case .watcherActivity:
            return "Activity"
        case nil:
            return "Select..."
        }
    }

    private var currentAccessibilityLabel: String {
        if case .savedQuery(let query) = selection { return current(query).accessibilityLabel }
        return currentName
    }

    // MARK: - Body

    var body: some View {
        Menu {
            // Queries with reminders
            if !reminderQueries.isEmpty {
                Section("Reminders") {
                    ForEach(reminderQueries) { query in
                        Button {
                            selection = .savedQuery(query)
                        } label: {
                            Label(query.name, systemImage: query.icon)
                                .accessibilityLabel(query.accessibilityLabel)
                        }
                    }
                }
            }

            // Saved Queries section (queries without reminders)
            if !regularQueries.isEmpty {
                Section("Saved Queries") {
                    ForEach(regularQueries) { query in
                        Button {
                            selection = .savedQuery(query)
                        } label: {
                            Label(query.name, systemImage: query.icon)
                                .accessibilityLabel(query.accessibilityLabel)
                        }
                    }
                }
            }

            // Reviews section
            if let inProgressCount, let activityCount {
                Section("Reviews") {
                    if featureFlags.showReviewedPRsSection {
                        Button {
                            selection = .reviewedPRs
                        } label: {
                            Label("Reviewed PRs (\(reviewedPRCount))", systemImage: "checkmark.seal.fill")
                        }
                    }
                    Button {
                        selection = .reviewsInProgress
                    } label: {
                        Label(inProgressCount > 0 ? "In progress (\(inProgressCount))" : "In progress",
                              systemImage: "hourglass")
                    }
                    Button {
                        selection = .watcherActivity
                    } label: {
                        Label(activityCount > 0 ? "Activity (\(activityCount) new)" : "Activity",
                              systemImage: "clock.arrow.circlepath")
                    }
                }
            } else if featureFlags.showReviewedPRsSection && reviewedPRCount > 0 {
                Section("Reviews") {
                    Button {
                        selection = .reviewedPRs
                    } label: {
                        Label("Reviewed PRs (\(reviewedPRCount))", systemImage: "checkmark.seal.fill")
                    }
                }
            }

            if let onNewQuery, featureFlags.githubEnabled {
                Divider()
                Button("New PR Query…", systemImage: "plus", action: onNewQuery)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: currentIcon)
                Text(currentName)
                if let inProgressCount, inProgressCount > 0 {
                    Text("· \(inProgressCount) in progress")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel(currentAccessibilityLabel)
        }
    }
}

#Preview {
    @Previewable @State var selection: SidebarSelection? = nil

    TabBarView(
        selection: $selection,
        savedQueries: [],
        reviewedPRCount: 5
    )
    .padding()
}
