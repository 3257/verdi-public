import SwiftUI
import SessionReplayKit

// MARK: - Panes

/// One entry in the Settings sidebar. Order here is the order on screen.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case layout
    case repositories
    case review
    case watch
    case notes
    case health
    case insights
    case debug
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .layout: "Layout"
        case .repositories: "Repositories"
        case .review: "Review"
        case .watch: "Watch"
        case .notes: "Notes & Findings"
        case .health: "Health"
        case .insights: "Insights"
        case .debug: "Debug"
        case .about: "About"
        }
    }

    /// Terms users are likely to search for when looking for a setting. Keep this close to the
    /// navigation model so the global Settings search does not need to inspect every pane's view.
    var searchKeywords: String {
        switch self {
        case .layout: "layout columns sidebar tidy triage deck diff toolbar compact quick actions command shortcut"
        case .general: "general appearance palette colors typography fonts text size feature flags integrations github token credentials authentication login"
        case .repositories: "repositories projects clones severity labels guidance teams github account effort preset claude configuration verification revalidation"
        case .review: "review provider account command codex presets models prompts focus areas tiers budgets worktrees readiness duplicate effort strategy opus sonnet haiku claude configuration verification verify revalidation revalidate automatic finding checks"
        case .watch: "watch watcher pause schedule duty weekdays teams notifications reminders saved queries menu bar dock badge"
        case .notes: "notes conventions sync git repository mirror feedback quoted code file paths ledger review ledger history costs tokens findings posted findings rejected carried verdict review documents privacy encryption password keychain encrypted exports"
        case .health: "health diagnostics checks github provider clone worktree"
        case .insights: "insights calibration costs findings history provider providers unknown provider claude codex custom repository breakdown"
        case .debug: "debug logs recording replay commands bug report crash"
        case .about: "about features help version"
        }
    }

    func matches(search query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return true }
        return "\(title) \(searchKeywords)".lowercased().contains(query)
    }

    var icon: String {
        switch self {
        case .general: "switch.2"
        case .layout: "rectangle.3.group"
        case .repositories: "folder"
        case .review: "checklist"
        case .watch: "eyes"
        case .notes: "text.book.closed"
        case .health: "heart.text.square"
        case .insights: "chart.bar.xaxis"
        case .debug: "ladybug"
        case .about: "info.circle"
        }
    }

    /// Sidebar groups: what you set up, what you read, and the rest
    static let groups: [(title: String, panes: [SettingsPane])] = [
        ("Setup", [.general, .layout, .repositories]),
        ("Reviewing", [.review, .watch, .notes]),
        ("Reports", [.health, .insights]),
        ("", [.debug, .about])
    ]

    var screen: AppScreen.SettingsScreen {
        switch self {
        case .general: .general
        case .layout: .layout
        case .repositories: .repositories
        case .review: .review
        case .watch: .watch
        case .notes: .notes
        case .health: .health
        case .insights: .insights
        case .debug: .debug
        case .about: .about
        }
    }
}

/// Search targets are visible settings sections or controls, not just sidebar panes. Multiple
/// controls may share a section anchor; the result still names the control the user searched for.
struct SettingsSearchItem: Identifiable, Hashable {
    let id: String
    let title: String
    let pane: SettingsPane
    let reviewPage: ReviewSettingsPage?
    let anchor: String
    let keywords: String

    var location: String {
        [pane.title, reviewPage?.title].compactMap { $0 }.joined(separator: " › ")
    }

    func matches(_ query: String) -> Bool {
        matches(query, additionalText: [])
    }

    func matches(_ query: String, additionalText: Set<String>) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let searchable = "\(title) \(location) \(keywords) \(additionalText.joined(separator: " "))"
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return !words.isEmpty && words.allSatisfy {
            searchable.contains($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))
        }
    }

    private static func item(_ id: String, _ title: String, _ pane: SettingsPane,
                             _ anchor: String, _ keywords: String = "",
                             page: ReviewSettingsPage? = nil) -> Self {
        Self(id: id, title: title, pane: pane, reviewPage: page, anchor: anchor, keywords: keywords)
    }

    static let all: [Self] = [
        item("general.integrations", "Integrations and GitHub account", .general, "general.integrations", "authentication token feature flags"),
        item("general.github-token", "GitHub token profiles", .general, "general.integrations", "credentials authentication PAT"),
        item("general.ai", "AI Features", .general, "general.ai", "agent switches"),
        item("general.privacy", "Privacy and diagnostics", .general, "general.privacy", "telemetry crash reporting consent"),
        item("general.filters", "Query Filters", .general, "general.filters", "team ticket prefix"),
        item("general.appearance", "Appearance", .general, "general.appearance", "palette colors text size typography"),
        item("general.palette", "Palette", .general, "general.appearance", "theme colors"),
        item("general.text-size", "Text size", .general, "general.appearance", "font typography"),
        item("layout.window", "Main window", .layout, "layout.window", "three two columns sidebar"),
        item("layout.review", "Review screen", .layout, "layout.review", "tidy classic filters findings"),
        item("layout.review-header", "Review header", .layout, "layout.review-header",
             "buttons open pr terminal review again re-review actions menu"),
        item("layout.findings", "Findings list or triage deck", .layout, "layout.findings", "deck keys"),
        item("layout.finding-actions", "Finding actions", .layout, "layout.finding-actions",
             "buttons icons investigate ask edit delete bar strip agent menu"),
        item("layout.diff", "Diff toolbar", .layout, "layout.diff", "compact view menu window"),
        item("layout.quick-actions", "Quick actions", .layout, "layout.quick-actions", "command search shortcut"),
        item("general.display", "File Path Depth", .general, "general.display", "display diff paths"),
        item("general.setup", "First-run setup", .general, "general.setup", "onboarding github provider"),
        item("repositories.list", "Configured repositories", .repositories, "repositories.list", "add edit remove clone github account team discovery review overrides"),
        item("review.provider", "PR Review Provider", .review, "review.provider", "Claude Codex custom command arguments account configuration", page: .provider),
        item("review.claude-config", "Claude configuration", .review, "review.provider", "account folder authentication", page: .provider),
        item("review.codex-home", "Codex home", .review, "review.provider", "account folder authentication CODEX_HOME", page: .provider),
        item("review.configuration", "Review Configuration", .review, "review.configuration", "preset model effort focus areas agents tiers budgets", page: .review),
        item("review.preset", "Preset", .review, "review.configuration", "Quick Balanced Deep Exhaustive Security", page: .review),
        item("review.effort", "Effort", .review, "review.configuration", "reasoning low medium high", page: .review),
        item("review.models", "Provider models", .review, "review.configuration", "Claude Codex model selection", page: .review),
        item("review.budgets", "Agent budgets", .review, "review.configuration", "tool calls size thresholds", page: .review),
        item("review.severity", "Severity Labels", .review, "review.severity", "finding words critical warning", page: .review),
        item("review.readiness", "Before a Review", .review, "review.readiness", "readiness checks draft conflicts warn", page: .review),
        item("review.posting", "Posting Findings", .review, "review.posting", "confirmation verdict summary", page: .review),
        item("review.batch", "PR Batch Review", .review, "review.batch", "concurrent reviews concurrency", page: .review),
        item("review.revalidation", "Finding Revalidation", .review, "review.revalidation", "verification verify automatic model effort provider", page: .revalidation),
        item("review.automatic-revalidation", "Automatic revalidation", .review, "review.revalidation", "medium high confidence findings", page: .revalidation),
        item("review.worktrees", "Review Worktrees", .review, "review.worktrees", "clone slots stale locks cleanup search folders", page: .advanced),
        item("review.clone-folders", "Clone search folders", .review, "review.worktrees", "local repository discovery", page: .advanced),
        item("review.context", "Agent Context", .review, "review.context", "instructions guidance files inline changed files", page: .advanced),
        item("watch.schedule", "PR Watch", .watch, "watch.schedule", "watcher schedule duty days pause teams"),
        item("watch.duty-days", "Watcher duty days", .watch, "watch.schedule", "schedule weekdays"),
        item("watch.teams", "Teams that need me", .watch, "watch.schedule", "requested review team filters"),
        item("watch.notifications", "Notifications", .watch, "watch.notifications", "permission alerts"),
        item("watch.reminders", "Saved Query Reminders", .watch, "watch.reminders", "saved query notifications schedules test"),
        item("notes.list", "Review Notes", .notes, "notes.list", "conventions findings guidance"),
        item("notes.sync", "Git mirror and review documents", .notes, "notes.sync", "sync feedback ledger quoted code paths notes folder write read back"),
        item("notes.ledger", "Review ledger", .notes, "notes.sync", "dates models usage counts verdicts"),
        item("notes.documents", "Review documents", .notes, "notes.sync", "full text context quoted code"),
        item("notes.encryption", "Export encryption", .notes, "notes.encryption", "password keychain archive available encryption"),
        item("health.checks", "Health Checks", .health, "health.checks", "github provider clone worktree diagnostics"),
        item("insights.overview", "Insights Overview", .insights, "insights.top", "period provider cost findings"),
        item("insights.memory", "Review Memory", .insights, "insights.memory", "feedback prompt learning"),
        item("debug.recording", "Session Recording", .debug, "debug.recording", "events logging"),
        item("debug.export", "Export Session Logs", .debug, "debug.export", "copy bug report jsonl text"),
        item("debug.bug-report", "Copy bug report", .debug, "debug.export", "diagnostics support"),
        item("debug.statistics", "Session Statistics", .debug, "debug.statistics", "events buffer"),
        item("debug.commands", "Recent Commands", .debug, "debug.commands", "process log"),
        item("debug.crashes", "Crash Reporting", .debug, "debug.crashes", "sentry test crash non-fatal reports"),
        item("about.features", "Features and version", .about, "about.features", "about help feature list")
    ]

    static func results(for query: String, in pane: SettingsPane? = nil,
                       bodyTextByAnchor: [String: Set<String>] = [:]) -> [Self] {
        let candidates = all.filter { pane == nil || $0.pane == pane }
        let directAnchors = Set(candidates.filter { $0.matches(query) }.map(\.anchor))
        var bodyAnchors = Set<String>()
        return candidates.filter { item in
            if item.matches(query) { return true }
            guard !directAnchors.contains(item.anchor), !bodyAnchors.contains(item.anchor),
                  item.matches(query, additionalText: SettingsSearchCorpus.byAnchor[item.anchor, default: []]
                    .union(bodyTextByAnchor[item.anchor, default: []])) else { return false }
            bodyAnchors.insert(item.anchor)
            return true
        }
    }
}

struct SettingsSearchNavigation: Equatable {
    let id: UUID
    let pane: SettingsPane
    let anchor: String
}

struct SettingsSearchScope: Equatable {
    let query: String
    let anchors: Set<String>
    let bodyTextByAnchor: [String: Set<String>]

    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !anchors.isEmpty
    }

    static func make(query: String, pane: SettingsPane, reviewPage: ReviewSettingsPage? = nil,
                     bodyTextByAnchor: [String: Set<String>] = [:]) -> Self {
        let items = SettingsSearchItem.results(for: query, in: pane, bodyTextByAnchor: bodyTextByAnchor).filter {
            pane != .review || reviewPage == nil || $0.reviewPage == reviewPage
        }
        var anchors = Set(items.map(\.anchor))
        if anchors.contains("notes.encryption") { anchors.insert("notes.sync") }
        return Self(query: query, anchors: anchors, bodyTextByAnchor: bodyTextByAnchor)
    }
}

@MainActor @Observable
final class SettingsSearchTextIndex {
    private(set) var textByAnchorAndID: [String: [UUID: String]] = [:]

    var bodyTextByAnchor: [String: Set<String>] {
        var text = SettingsSearchCorpus.byAnchor
        for (anchor, values) in textByAnchorAndID {
            text[anchor, default: []].formUnion(values.values)
        }
        return text
    }

    func register(_ text: String, id: UUID, for anchor: String) {
        guard !anchor.isEmpty else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            textByAnchorAndID[anchor]?[id] = nil
            return
        }
        guard textByAnchorAndID[anchor]?[id] != text else { return }
        textByAnchorAndID[anchor, default: [:]][id] = text
    }
}

private struct SettingsSearchScopeKey: EnvironmentKey {
    static let defaultValue = SettingsSearchScope(query: "", anchors: [], bodyTextByAnchor: [:])
}

private struct SettingsSearchAnchorKey: EnvironmentKey {
    static let defaultValue = ""
}

private struct SettingsSearchTextIndexKey: EnvironmentKey {
    static let defaultValue: SettingsSearchTextIndex? = nil
}

extension EnvironmentValues {
    var settingsSearchScope: SettingsSearchScope {
        get { self[SettingsSearchScopeKey.self] }
        set { self[SettingsSearchScopeKey.self] = newValue }
    }

    var settingsSearchAnchor: String {
        get { self[SettingsSearchAnchorKey.self] }
        set { self[SettingsSearchAnchorKey.self] = newValue }
    }

    var settingsSearchTextIndex: SettingsSearchTextIndex? {
        get { self[SettingsSearchTextIndexKey.self] }
        set { self[SettingsSearchTextIndexKey.self] = newValue }
    }
}

private struct SettingsSearchSectionModifier: ViewModifier {
    @Environment(\.settingsSearchScope) private var scope
    let anchor: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if !scope.isFiltering || scope.anchors.contains(anchor) {
            content.environment(\.settingsSearchAnchor, anchor)
        }
    }
}

/// Collection owners index their complete current data, including rows outside a lazy viewport.
private struct SettingsSearchContentModifier: ViewModifier {
    @Environment(\.settingsSearchTextIndex) private var index
    @State private var registrationID = UUID()
    let values: [String]
    let anchor: String

    func body(content: Content) -> some View {
        content.onChange(of: values, initial: true) { _, values in
            index?.register(values.joined(separator: "\n"), id: registrationID, for: anchor)
        }
    }
}

struct SettingsSearchableText: View {
    let value: String
    @State private var registrationID = UUID()
    @Environment(\.settingsSearchScope) private var scope
    @Environment(\.settingsSearchAnchor) private var anchor
    @Environment(\.settingsSearchTextIndex) private var textIndex

    init(_ value: String) {
        self.value = value
    }

    var body: some View {
        Text(Self.highlightedText(value, query: scope.query))
            .onAppear { textIndex?.register(value, id: registrationID, for: anchor) }
            .onChange(of: value) { _, newValue in textIndex?.register(newValue, id: registrationID, for: anchor) }
    }

    static func highlightedText(_ value: String, query: String) -> AttributedString {
        var attributed = AttributedString(value)
        for range in matchingRanges(in: value, query: query) {
            guard let attributedRange = Range(range, in: attributed) else { continue }
            attributed[attributedRange].backgroundColor = Color.yellow.opacity(0.42)
            attributed[attributedRange].foregroundColor = Color.primary
        }
        return attributed
    }

    static func matchingRanges(in value: String, query: String) -> [Range<String.Index>] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var ranges: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var searchStart = value.startIndex
            while searchStart < value.endIndex,
                  let range = value.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<value.endIndex) {
                ranges.append(range)
                searchStart = range.upperBound
            }
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}

/// Native controls keep their interaction and accessibility; their visible labels share the
/// same indexing and highlighting as explanatory text and dynamic rows.
struct SettingsToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) { SettingsSearchableText(title) }
    }
}

struct SettingsPicker<Selection: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Selection
    let content: Content

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder content: () -> Content) {
        self.title = title
        _selection = selection
        self.content = content()
    }

    var body: some View {
        Picker(selection: $selection) { content } label: { SettingsSearchableText(title) }
    }
}

struct SettingsLabel: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label { SettingsSearchableText(title) } icon: { Image(systemName: systemImage) }
    }
}

struct SettingsButton: View {
    let title: String
    let systemImage: String?
    let role: ButtonRole?
    let action: () -> Void

    init(_ title: String, systemImage: String? = nil, role: ButtonRole? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            if let systemImage {
                SettingsLabel(title, systemImage: systemImage)
            } else {
                SettingsSearchableText(title)
            }
        }
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section { content } header: { SettingsSearchableText(title) }
    }
}

struct SettingsLabeledContent: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent { SettingsSearchableText(value) } label: { SettingsSearchableText(title) }
    }
}

/// Search indexes field labels and prompts, never editable values or credentials.
struct SettingsTextField: View {
    let title: String
    @Binding var text: String
    var prompt: String?
    @Environment(\.settingsSearchScope) private var scope
    @Environment(\.settingsSearchAnchor) private var anchor

    init(_ title: String, text: Binding<String>, prompt: String? = nil) {
        self.title = title
        _text = text
        self.prompt = prompt
    }

    var body: some View {
        TextField(text: $text,
                  prompt: Text(SettingsSearchableText.highlightedText(prompt ?? title, query: scope.query))) {
            SettingsSearchableText(title)
        }
        .settingsSearchContent([title, prompt ?? title], anchor: anchor)
    }
}

struct SettingsSecureField: View {
    let title: String
    @Binding var text: String
    @Environment(\.settingsSearchScope) private var scope

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        SecureField(text: $text,
                    prompt: Text(SettingsSearchableText.highlightedText(title, query: scope.query))) {
            SettingsSearchableText(title)
        }
    }
}

struct SettingsUnavailableView: View {
    let title: String
    let systemImage: String
    let description: String

    init(_ title: String, systemImage: String, description: String) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        ContentUnavailableView {
            SettingsLabel(title, systemImage: systemImage)
        } description: {
            SettingsSearchableText(description)
        }
    }
}

struct SettingsRelativeText: View {
    let prefix: String
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let age = RelativeAgeClock.referenceDate.map { RelativeAgeFormat.numeric(date, relativeTo: $0) }
                ?? date.formatted(.relative(presentation: .numeric))
            SettingsSearchableText("\(prefix)\(age)")
        }
    }
}

extension View {
    func settingsSearchContent(_ values: [String], anchor: String) -> some View {
        modifier(SettingsSearchContentModifier(values: values, anchor: anchor))
    }

    func settingsSearchSection(_ anchor: String) -> some View {
        modifier(SettingsSearchSectionModifier(anchor: anchor))
    }
}

/// Carries a one-shot destination into the Settings scene. Requests can be made before the scene
/// exists (for example, while first-run setup is open) and are consumed when Settings appears.
@MainActor @Observable
final class SettingsPaneRouter {
    struct Request: Equatable, Sendable {
        let id: UUID
        let pane: SettingsPane
        let reviewPage: ReviewSettingsPage?
    }

    static let shared = SettingsPaneRouter()

    private(set) var pendingRequest: Request?

    func request(_ pane: SettingsPane, reviewPage: ReviewSettingsPage? = nil) {
        pendingRequest = Request(id: UUID(), pane: pane, reviewPage: reviewPage)
    }

    @discardableResult
    func consume(_ request: Request) -> SettingsPane? {
        guard pendingRequest == request else { return nil }
        pendingRequest = nil
        return request.pane
    }
}

// MARK: - Window

/// Settings window: a sidebar of panes on the left, the selected pane on the right.
/// A plain HStack rather than NavigationSplitView: the Settings scene has no toolbar for a split
/// view to attach to, so its panes would scroll under the title bar and the sidebar toggle would
/// float over the list.
struct SettingsView: View {
    @State private var selection: SettingsPane? = .general
    @State private var searchText = ""
    @State private var searchTextIndex = SettingsSearchTextIndex()
    @State private var reviewPage: ReviewSettingsPage = .review
    @State private var searchNavigation: SettingsSearchNavigation?
    @State private var paneRouter = SettingsPaneRouter.shared
    private var configStore = ConfigurationStore.shared

    private var pane: SettingsPane { selection ?? .general }
    private var matchingSearchItems: [SettingsSearchItem] {
        SettingsSearchItem.results(for: searchText, in: pane, bodyTextByAnchor: searchTextIndex.bodyTextByAnchor).filter {
            pane != .review || $0.reviewPage == reviewPage
        }
    }
    private var visibleGroups: [(title: String, panes: [SettingsPane])] {
        SettingsPane.groups.compactMap { group in
            let panes = group.panes.filter {
                $0.matches(search: searchText) ||
                    !SettingsSearchItem.results(for: searchText, in: $0,
                                                bodyTextByAnchor: searchTextIndex.bodyTextByAnchor).isEmpty
            }
            return panes.isEmpty ? nil : (group.title, panes)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { selection }, set: { selected in
                // Nested result buttons route explicitly. List can deselect their untagged row
                // afterwards or replay the old pane selection; keep the result destination.
                guard let selected else { return }
                guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                selection = selected
                if selected == .review { reviewPage = .matching(search: searchText) }
            })) {
                Section {
                    TextField("Search Settings", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("settings-search")
                        .padding(.bottom, 4)
                }
                ForEach(visibleGroups, id: \.title) { group in
                    if group.title.isEmpty {
                        ForEach(group.panes) { pane in sidebarRows(for: pane) }
                    } else {
                        Section(group.title) {
                            ForEach(group.panes) { pane in sidebarRows(for: pane) }
                        }
                    }
                }
                if visibleGroups.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 200)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                Text(SettingsSearchableText.highlightedText(pane.title, query: searchText))
                    .font(AppTypography.font(.title2).bold())
                    .accessibilityIdentifier("settings-pane-title")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                Divider()
                ScrollViewReader { proxy in
                    SettingsPaneView(pane: pane, configStore: configStore, reviewPage: $reviewPage)
                        .environment(\.settingsSearchScope,
                                     .make(query: searchText, pane: pane, reviewPage: reviewPage,
                                           bodyTextByAnchor: searchTextIndex.bodyTextByAnchor))
                        .environment(\.settingsSearchTextIndex, searchTextIndex)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .trackScreen(AppScreen.settings(pane.screen))
                    .id(pane)
                    .task(id: "\(pane.rawValue)|\(reviewPage.rawValue)|\(searchText)|\(searchNavigation?.id.uuidString ?? "")") {
                        let matchingItems = matchingSearchItems
                        guard !matchingItems.isEmpty else { return }
                        let requestedAnchor = searchNavigation.flatMap { target in
                            target.pane == pane && matchingItems.contains(where: { $0.anchor == target.anchor })
                                ? target.anchor : nil
                        }
                        let anchor = requestedAnchor ?? matchingItems[0].anchor
                        await Task.yield() // Let the filtered pane and Review subpage lay out first.
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                }
            }
        }
        .frame(width: 900, height: 660)
        .trackScreen(AppScreen.settings(.main))
        .onAppear(perform: consumePaneRequest)
        .onChange(of: paneRouter.pendingRequest) { _, _ in consumePaneRequest() }
        .onChange(of: searchText) { _, query in
            guard pane == .review else { return }
            let items = SettingsSearchItem.results(for: query, in: .review,
                                                  bodyTextByAnchor: searchTextIndex.bodyTextByAnchor)
            guard !items.isEmpty else { return }
            let currentPageHasMatch = items.contains { ($0.reviewPage ?? .review) == reviewPage }
            if !currentPageHasMatch {
                reviewPage = items.first?.reviewPage ?? .review
            }
        }
    }

    @ViewBuilder
    private func sidebarRows(for pane: SettingsPane) -> some View {
        Label {
            Text(SettingsSearchableText.highlightedText(pane.title, query: searchText))
        } icon: {
            Image(systemName: pane.icon)
        }
            .accessibilityIdentifier("settings-pane-\(pane.rawValue)")
            .simultaneousGesture(TapGesture().onEnded {
                selection = pane
                if pane == .review { reviewPage = .matching(search: searchText) }
            })
            .tag(pane)
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ForEach(SettingsSearchItem.results(for: searchText, in: pane,
                                               bodyTextByAnchor: searchTextIndex.bodyTextByAnchor)) { item in
                Button {
                    selection = item.pane
                    if let page = item.reviewPage { reviewPage = page }
                    searchNavigation = SettingsSearchNavigation(id: UUID(), pane: item.pane, anchor: item.anchor)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SettingsSearchableText.highlightedText(item.title, query: searchText))
                            .font(AppTypography.font(.callout))
                        Text(SettingsSearchableText.highlightedText(item.location, query: searchText))
                            .font(AppTypography.font(.caption2)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-result-\(item.id)")
            }
        }
    }

    @MainActor
    private func consumePaneRequest() {
        guard let request = paneRouter.pendingRequest,
              let requestedPane = paneRouter.consume(request) else { return }
        searchText = ""
        searchNavigation = nil
        selection = requestedPane
        if requestedPane == .review { reviewPage = request.reviewPage ?? .review }
    }
}

/// The content for one pane
private struct SettingsPaneView: View {
    let pane: SettingsPane
    let configStore: ConfigurationStore
    @Binding var reviewPage: ReviewSettingsPage

    var body: some View {
        switch pane {
        case .general: GeneralSettingsPane()
        case .layout: LayoutSettingsPane()
        case .repositories: RepositoriesSettingsTab(configStore: configStore)
        case .review: ReviewSettingsPane(page: $reviewPage)
        case .watch: WatchSettingsPane()
        case .notes: NotesSettingsPane()
        case .health: HealthSettingsTab()
        case .insights: InsightsSettingsTab()
        case .debug: DebugSettingsTab()
        case .about: AboutView().id("about.features").settingsSearchSection("about.features")
        }
    }
}

// MARK: - Shared Components

/// Shows the source of a credential value (App Settings, Environment Variable, or Not Set)
struct SourceIndicator: View {
    let source: CredentialStore.CredentialSource

    var body: some View {
        SettingsSearchableText(source.rawValue)
            .font(AppTypography.font(.caption2))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(backgroundColor)
            .foregroundStyle(foregroundColor)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
    }

    private var backgroundColor: Color {
        switch source {
        case .appSettings: return .appPrimary.opacity(0.2)
        case .environmentVariable: return Color.appSuccess.opacity(0.2)
        case .notSet: return .gray.opacity(0.2)
        }
    }

    private var foregroundColor: Color {
        switch source {
        case .appSettings: return .appPrimary
        case .environmentVariable: return Color.appSuccess
        case .notSet: return .gray
        }
    }
}

/// A toggle row for feature flags with icon, name, and description
struct FeatureToggleRow: View {
    let icon: String
    let name: String
    let description: String
    @Binding var isEnabled: Bool

    var body: some View {
        Toggle(isOn: $isEnabled) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(AppTypography.font(.title3))
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    SettingsSearchableText(name)
                        .font(AppTypography.font(.body))
                    SettingsSearchableText(description)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
    }
}

#Preview {
    SettingsView()
}
