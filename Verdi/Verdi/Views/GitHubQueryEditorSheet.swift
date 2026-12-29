import AppKit
import SwiftUI

/// Sheet for creating or editing a saved GitHub query
struct GitHubQueryEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let mode: Mode
    let onSave: (SavedGitHubQuery) -> Void
    /// Called with the query being edited when the user confirms Delete; the owner removes it.
    var onDelete: ((SavedGitHubQuery) -> Void)?
    @Bindable var configStore: ConfigurationStore
    @State private var featureFlags = FeatureFlags.shared
    @State private var confirmDelete = false

    // Basic info
    @State private var name: String = ""
    @State private var icon: String = "arrow.triangle.pull"
    @State private var iconAccessibilityLabel: String?
    @State private var customIconName = ""
    @State private var customIconAccessibilityLabel = ""

    // Query fields
    @State private var repoPath: String = ""
    @State private var ticketPrefix: String = ""
    @State private var states: Set<SavedGitHubQuery.QueryState> = []
    @State private var involvement: QueryInvolvement = .needsMe
    @State private var requestedTeamPaths: Set<String> = []
    @State private var timeValue: Int = 2
    @State private var timeUnit: TimeUnit = .weeks

    /// Repository options from ConfigurationStore
    private var repositoryOptions: [(path: String, display: String)] {
        configStore.enabledRepositories.map { ($0.repoPath, $0.displayName) }
    }

    // Reminder fields
    @State private var reminderEnabled: Bool = false
    @State private var reminderTime: Date = Calendar.current.date(from: DateComponents(hour: 9, minute: 0)) ?? Date()
    @State private var reminderFrequency: ReminderFrequency = .daily
    @State private var reminderWeekday: Int = 2  // Monday

    enum ReminderFrequency: String, CaseIterable {
        case daily = "Daily"
        case weekly = "Weekly"
    }

    /// Weekday options for weekly reminders
    static let weekdays: [(Int, String)] = [
        (1, "Sunday"),
        (2, "Monday"),
        (3, "Tuesday"),
        (4, "Wednesday"),
        (5, "Thursday"),
        (6, "Friday"),
        (7, "Saturday")
    ]

    enum Mode {
        case create
        case edit(SavedGitHubQuery)

        var isCreate: Bool {
            if case .create = self { return true }
            return false
        }

        var existingQuery: SavedGitHubQuery? {
            if case .edit(let query) = self { return query }
            return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            header

            Divider()

            // Form content
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    queryInfoSection
                    queryFieldsSection
                    reminderSection
                }
                .padding()
            }

            Divider()

            // Footer
            footer
        }
        .frame(width: 450, height: 480)
        .onAppear {
            // Set default repo path if not set (for new queries)
            if repoPath.isEmpty, let firstRepo = configStore.enabledRepositories.first {
                repoPath = firstRepo.repoPath
            }
            loadExistingQuery()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text(mode.isCreate ? "New PR Query" : "Edit PR Query")
                .font(AppTypography.font(.headline))
            Spacer()
            ExpandableIconButton("Cancel", systemImage: "xmark") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding()
    }

    // MARK: - Query Info Section

    private var queryInfoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Query Info")
                .font(AppTypography.font(.subheadline))
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Name")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                TextField("e.g. My open PRs, Merged last week", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Icon")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                if iconAccessibilityLabel != nil || !SavedGitHubQuery.availableIcons.contains(icon) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Current saved icon")
                            .font(AppTypography.font(.caption2).weight(.medium))
                            .foregroundStyle(.secondary)
                        iconTile(symbol: icon, accessibilityLabel: iconAccessibilityLabel ?? "Custom icon")
                            .background(Color.appAction.opacity(0.2))
                    }
                }
                ForEach(SavedGitHubQuery.IconCategory.allCases) { category in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(category.rawValue)
                            .font(AppTypography.font(.caption2).weight(.medium))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(36)), count: 8), spacing: 6) {
                            ForEach(SavedGitHubQuery.iconOptions.filter { $0.category == category }) { option in
                                Button {
                                    icon = option.symbol
                                    iconAccessibilityLabel = nil
                                } label: {
                                    Image(systemName: option.symbol)
                                        .font(.system(size: 16))
                                        .frame(width: 32, height: 32)
                                        .background(icon == option.symbol && iconAccessibilityLabel == nil ? Color.appAction.opacity(0.2) : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.name)
                                .accessibilityAddTraits(icon == option.symbol ? .isSelected : [])
                                .help(option.name)
                            }
                        }
                    }
                }

                customIconSection
            }
        }
    }

    private var customIconSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Custom SF Symbol")
                .font(AppTypography.font(.caption2).weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                iconTile(
                    symbol: customIconName,
                    accessibilityLabel: customIconAccessibilityLabel.isEmpty ? "Custom icon preview" : customIconAccessibilityLabel
                )
                VStack(alignment: .leading, spacing: 6) {
                    TextField("SF Symbol name", text: $customIconName)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("query-custom-icon-symbol")
                    TextField("Accessibility label", text: $customIconAccessibilityLabel)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("query-custom-icon-label")
                }
            }

            HStack {
                Text("Use an SF Symbols name. The icon displays at 16 pt inside a 32 pt tile.")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Use custom icon") {
                    icon = customIconName.trimmingCharacters(in: .whitespacesAndNewlines)
                    iconAccessibilityLabel = customIconAccessibilityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!isCustomIconValid)
                .accessibilityIdentifier("query-use-custom-icon")
            }
        }
        .padding(.top, 4)
    }

    private func iconTile(symbol: String, accessibilityLabel: String) -> some View {
        let candidate = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbolExists = !candidate.isEmpty && NSImage(systemSymbolName: candidate, accessibilityDescription: accessibilityLabel) != nil
        return Group {
            if symbolExists {
                Image(systemName: candidate)
                    .accessibilityLabel(accessibilityLabel)
            } else {
                Image(systemName: "questionmark.square.dashed")
                    .accessibilityLabel("Invalid SF Symbol name")
            }
        }
        .font(.system(size: 16))
        .frame(width: 32, height: 32)
        .background(Color.appQuietFill)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(symbolExists ? accessibilityLabel : "Invalid SF Symbol name")
    }

    private var isCustomIconValid: Bool {
        let symbol = customIconName.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = customIconAccessibilityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return !label.isEmpty && NSImage(systemSymbolName: symbol, accessibilityDescription: label) != nil
    }

    // MARK: - Query Fields Section

    private var queryFieldsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Query Fields")
                .font(AppTypography.font(.subheadline))
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            // Repository
            VStack(alignment: .leading, spacing: 4) {
                Text("Repository")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                Picker("Repository", selection: $repoPath) {
                    ForEach(repositoryOptions, id: \.path) { option in
                        Text(option.display).tag(option.path)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if featureFlags.ticketPrefixQueryFilterEnabled {
                // Ticket Prefix (optional)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ticket Prefix (optional)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    TextField("e.g. PROJ, TEAM", text: $ticketPrefix)
                        .textFieldStyle(.roundedBorder)
                    Text("Filters PRs to those containing this prefix in the title")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.tertiary)
                }
            }

            // State
            VStack(alignment: .leading, spacing: 4) {
                Text("PR State")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                StateChips(options: SavedGitHubQuery.QueryState.chipOptions, selection: $states,
                           accessibilityPrefix: "editor")
            }

            // Involvement
            VStack(alignment: .leading, spacing: 4) {
                Text("Involvement")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                AppSegmentedControl(
                    options: QueryInvolvement.allCases,
                    selection: $involvement,
                    label: { $0.rawValue },
                    accessibilityPrefix: "editor-involvement"
                )
                .accessibilityLabel("Involvement")
                .help(involvement.help)
            }

            if featureFlags.teamQueryFilterEnabled && involvement == .team {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Team Review Request")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    GitHubTeamFilterPicker(selection: $requestedTeamPaths)
                }
            }

            // Time Range
            VStack(alignment: .leading, spacing: 4) {
                Text("Time Range")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text("Last")
                    TextField("", value: $timeValue, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 50)
                    Picker("", selection: $timeUnit) {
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
    }

    // MARK: - Reminder Section

    private var reminderSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reminder")
                .font(AppTypography.font(.subheadline))
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            Toggle("Enable Reminder", isOn: $reminderEnabled)

            if reminderEnabled {
                VStack(alignment: .leading, spacing: 12) {
                    // Frequency picker
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Frequency")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                        Picker("Frequency", selection: $reminderFrequency) {
                            ForEach(ReminderFrequency.allCases, id: \.self) { freq in
                                Text(freq.rawValue).tag(freq)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    // Weekday picker (only for weekly)
                    if reminderFrequency == .weekly {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Day")
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                            Picker("Day", selection: $reminderWeekday) {
                                ForEach(Self.weekdays, id: \.0) { weekday in
                                    Text(weekday.1).tag(weekday.0)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }

                    // Time picker
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Time")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                        DatePicker("", selection: $reminderTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                    }

                    // Info text
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                        Text(reminderDescription)
                    }
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                }
                .padding(.leading, 4)
            }
        }
    }

    private var reminderDescription: String {
        let timeFormatter = DateFormatter()
        timeFormatter.timeStyle = .short

        if reminderFrequency == .weekly {
            let weekdayName = Self.weekdays.first { $0.0 == reminderWeekday }?.1 ?? "Monday"
            return "You'll be reminded every \(weekdayName) at \(timeFormatter.string(from: reminderTime))"
        } else {
            return "You'll be reminded daily at \(timeFormatter.string(from: reminderTime))"
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if !mode.isCreate {
                ExpandableIconButton("Delete", systemImage: "trash", role: .destructive) {
                    confirmDelete = true
                }
                .help("Delete this saved query")
            }
            Spacer()
            ExpandableIconButton("Save", systemImage: "checkmark") {
                saveQuery()
            }
            .buttonStyle(.consistentPrimary)
            .disabled(!isValid)
            .keyboardShortcut(.defaultAction)
        }
        .padding()
        .alert("Delete “\(name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { deleteQuery() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved query. This cannot be undone.")
        }
    }

    // MARK: - Validation

    private var isValid: Bool {
        !name.isEmpty
    }

    // MARK: - Actions

    private func loadExistingQuery() {
        guard let query = mode.existingQuery else { return }

        name = query.name
        icon = query.icon
        iconAccessibilityLabel = query.iconAccessibilityLabel
        if query.iconAccessibilityLabel != nil || !SavedGitHubQuery.availableIcons.contains(query.icon) {
            customIconName = query.icon
            customIconAccessibilityLabel = query.iconAccessibilityLabel ?? "Custom icon"
        }
        repoPath = query.repoPath
        ticketPrefix = query.ticketPrefix ?? ""
        states = query.states
        // Upgrade older saved queries that stored team paths alongside Needs me.
        involvement = query.requestedTeamPaths.isEmpty ? query.involvement : .team
        requestedTeamPaths = query.requestedTeamPaths
        timeValue = query.timeValue
        timeUnit = TimeUnit(rawValue: query.timeUnit) ?? .weeks

        // Load reminder settings
        reminderEnabled = query.reminderEnabled
        if let time = query.reminderTime {
            reminderTime = time
        }
        if let weekday = query.reminderWeekday {
            reminderFrequency = .weekly
            reminderWeekday = weekday
        } else {
            reminderFrequency = .daily
        }
    }

    private func deleteQuery() {
        guard let existing = mode.existingQuery else { return }
        onDelete?(existing)
        dismiss()
    }

    private func saveQuery() {
        // Determine reminder weekday (nil for daily, set for weekly)
        let weekday: Int? = reminderEnabled && reminderFrequency == .weekly ? reminderWeekday : nil

        if let existing = mode.existingQuery {
            var updated = existing
            updated.name = name
            updated.icon = icon
            updated.iconAccessibilityLabel = iconAccessibilityLabel
            updated.repoPath = repoPath
            updated.ticketPrefix = ticketPrefix.isEmpty ? nil : ticketPrefix
            updated.states = states
            updated.involvement = involvement
            updated.requestedTeamPaths = requestedTeamPaths
            updated.timeValue = timeValue
            updated.timeUnit = timeUnit.rawValue
            updated.reminderEnabled = reminderEnabled
            updated.reminderTime = reminderEnabled ? reminderTime : nil
            updated.reminderWeekday = weekday
            updated.updatedAt = Date()
            onSave(updated)
        } else {
            let query = SavedGitHubQuery(
                name: name,
                icon: icon,
                iconAccessibilityLabel: iconAccessibilityLabel,
                repoPath: repoPath,
                ticketPrefix: ticketPrefix.isEmpty ? nil : ticketPrefix,
                states: states,
                timeValue: timeValue,
                timeUnit: timeUnit.rawValue,
                reminderEnabled: reminderEnabled,
                reminderTime: reminderEnabled ? reminderTime : nil,
                reminderWeekday: weekday,
                involvement: involvement,
                requestedTeamPaths: requestedTeamPaths
            )
            onSave(query)
        }

        dismiss()
    }
}

#Preview("Create") {
    @Previewable @State var configStore = ConfigurationStore()
    GitHubQueryEditorSheet(mode: .create, onSave: { query in
        print("Saved: \(query.name)")
    }, configStore: configStore)
    .onAppear { configStore.load() }
}
