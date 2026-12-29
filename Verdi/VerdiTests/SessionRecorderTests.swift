import Testing
import Foundation
import SessionReplayKit
@testable import Verdi

// MARK: - ReplayEvent Tests

@Suite("ReplayEvent Tests")
struct ReplayEventTests {

    @Test("ReplayEvent encodes to valid JSON")
    func eventEncodesToJSON() throws {
        let screen = ScreenSnapshot(
            name: "IssueDetail",
            route: ["Dashboard", "IssueList", "IssueDetail"],
            displayData: ["issueKey": "MEDIA-123", "title": "Fix login bug"],
            uiState: ["isExpanded": true]
        )

        let action = ActionInfo(
            gesture: .tap,
            targetId: "generateSummaryButton",
            targetLabel: "Generate Summary"
        )

        let event = ReplayEvent(
            type: .tap,
            screen: screen,
            action: action
        )

        let jsonLine = event.toJSONLine()
        #expect(jsonLine != nil)
        #expect(jsonLine!.contains("IssueDetail"))
        #expect(jsonLine!.contains("MEDIA-123"))
        #expect(jsonLine!.contains("generateSummaryButton"))
    }

    @Test("ReplayEvent decodes from JSON line")
    func eventDecodesFromJSON() throws {
        let screen = ScreenSnapshot(name: "Dashboard")
        let event = ReplayEvent(type: .screenView, screen: screen)

        guard let jsonLine = event.toJSONLine() else {
            Issue.record("Failed to encode event")
            return
        }

        let decoded = ReplayEvent.fromJSONLine(jsonLine)
        #expect(decoded != nil)
        #expect(decoded?.type == .screenView)
        #expect(decoded?.screen.name == "Dashboard")
    }

    @Test("ReplayEvent roundtrip preserves all fields")
    func eventRoundtripPreservesFields() throws {
        let screen = ScreenSnapshot(
            name: "PRReview",
            route: ["Dashboard", "PRList", "PRReview"],
            displayData: ["prNumber": "456", "repo": "owner/repo"],
            uiState: ["isLoading": false, "hasComments": true]
        )

        let action = ActionInfo(
            gesture: .tap,
            targetId: "submitReviewButton",
            targetLabel: "Submit Review",
            inputValue: nil
        )

        let result = ResultInfo(
            success: true,
            summary: "Review submitted",
            duration: 2.5
        )

        let original = ReplayEvent(
            type: .tap,
            screen: screen,
            action: action,
            result: result,
            context: ["provider": "Claude"]
        )

        guard let jsonLine = original.toJSONLine(),
              let decoded = ReplayEvent.fromJSONLine(jsonLine) else {
            Issue.record("Failed roundtrip")
            return
        }

        #expect(decoded.type == original.type)
        #expect(decoded.screen == original.screen)
        #expect(decoded.action == original.action)
        #expect(decoded.result == original.result)
        #expect(decoded.context == original.context)
    }

    @Test("ReplayEvent formatted output is human-readable")
    func eventFormattedOutput() {
        let screen = ScreenSnapshot(name: "Dashboard")
        let event = ReplayEvent(
            type: .networkSuccess,
            screen: screen,
            result: ResultInfo.success("Loaded 23 issues", duration: 1.5),
            context: ["service": "Jira", "operation": "fetchIssues"]
        )

        let formatted = event.formatted()
        #expect(formatted.contains("NETWORKSUCCESS"))
        #expect(formatted.contains("Loaded 23 issues"))
        #expect(formatted.contains("service: Jira"))
    }
}

// MARK: - ScreenSnapshot Tests

@Suite("ScreenSnapshot Tests")
struct ScreenSnapshotTests {

    @Test("ScreenSnapshot equality works correctly")
    func snapshotEquality() {
        let a = ScreenSnapshot(name: "Dashboard", route: ["Dashboard"], displayData: ["count": "5"], uiState: ["isLoading": false])
        let b = ScreenSnapshot(name: "Dashboard", route: ["Dashboard"], displayData: ["count": "5"], uiState: ["isLoading": false])
        let c = ScreenSnapshot(name: "Settings", route: ["Settings"], displayData: [:], uiState: [:])

        #expect(a == b)
        #expect(a != c)
    }

    @Test("ScreenSnapshot unknown constant exists")
    func snapshotUnknownConstant() {
        let unknown = ScreenSnapshot.unknown
        #expect(unknown.name == "Unknown")
        #expect(unknown.route.isEmpty)
    }
}

// MARK: - ActionInfo Tests

@Suite("ActionInfo Tests")
struct ActionInfoTests {

    @Test("ActionInfo captures all gesture types")
    func actionInfoGestureTypes() {
        let gestures: [GestureType] = [.tap, .doubleTap, .longPress, .swipe, .drag, .pinch]

        for gesture in gestures {
            let action = ActionInfo(gesture: gesture, targetId: "test")
            #expect(action.gesture == gesture)
        }
    }

    @Test("ActionInfo with input value")
    func actionInfoWithInput() {
        let action = ActionInfo(
            gesture: .tap,
            targetId: "searchField",
            targetLabel: "Search",
            inputValue: "MEDIA-123"
        )

        #expect(action.inputValue == "MEDIA-123")
        #expect(action.targetLabel == "Search")
    }
}

// MARK: - ResultInfo Tests

@Suite("ResultInfo Tests")
struct ResultInfoTests {

    @Test("ResultInfo success factory")
    func resultInfoSuccessFactory() {
        let result = ResultInfo.success("Completed", duration: 1.0)
        #expect(result.success == true)
        #expect(result.summary == "Completed")
        #expect(result.duration == 1.0)
        #expect(result.errorMessage == nil)
    }

    @Test("ResultInfo failure factory")
    func resultInfoFailureFactory() {
        let result = ResultInfo.failure("Network timeout", duration: 5.0)
        #expect(result.success == false)
        #expect(result.errorMessage == "Network timeout")
        #expect(result.duration == 5.0)
    }
}

// MARK: - SessionRecorder Tests

@Suite("SessionRecorder Tests", .serialized)
struct SessionRecorderTests {

    @Test("SessionRecorder records events")
    func recorderRecordsEvents() async {
        let recorder = SessionRecorder.shared

        // Clear previous events
        await recorder.clear()
        // After clear, events should be empty
        let events = await recorder.events
        #expect(events.isEmpty)

        // Record an event
        await recorder.record(.tap, action: ActionInfo(gesture: .tap, targetId: "testButton"))

        let eventsAfter = await recorder.events
        #expect(eventsAfter.count == 1)
    }

    @Test("SessionRecorder respects ring buffer limit")
    func recorderRingBuffer() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        let originalMax = await recorder.maxEvents
        await recorder.setMaxEvents(10)

        // Record more than max
        for i in 0..<15 {
            await recorder.record(.tap, context: ["index": "\(i)"])
        }

        let events = await recorder.events
        #expect(events.count <= 10)

        // Verify oldest events were removed (index 0-4 should be gone)
        let firstEventIndex = events.first?.context["index"]
        #expect(firstEventIndex != "0")

        await recorder.setMaxEvents(originalMax)
    }

    @Test("SessionRecorder updates screen state")
    func recorderUpdatesScreen() async {
        let recorder = SessionRecorder.shared

        let screen = ScreenSnapshot(
            name: "TestScreen",
            route: ["Home", "TestScreen"],
            displayData: ["testKey": "testValue"],
            uiState: ["isActive": true]
        )

        await recorder.updateScreen(screen)

        let currentScreen = await recorder.currentScreen
        #expect(currentScreen.name == "TestScreen")
        #expect(currentScreen.route == ["Home", "TestScreen"])
    }

    @Test("SessionRecorder exports JSONL format")
    func recorderExportsJSONL() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.record(.screenView, screen: ScreenSnapshot(name: "Screen1"))
        await recorder.record(.tap, action: ActionInfo(gesture: .tap, targetId: "button1"))
        await recorder.record(.screenView, screen: ScreenSnapshot(name: "Screen2"))

        let jsonl = await recorder.exportJSONL()
        let lines = jsonl.split(separator: "\n")

        #expect(lines.count >= 3)

        // Each line should be valid JSON
        for line in lines {
            let data = line.data(using: .utf8)
            #expect(data != nil)
            let json = try? JSONSerialization.jsonObject(with: data!, options: [])
            #expect(json != nil)
        }
    }

    @Test("SessionRecorder exports readable format")
    func recorderExportsReadable() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.record(.appLaunch)
        await recorder.record(.screenView, screen: ScreenSnapshot(name: "Dashboard"))

        let readable = await recorder.exportReadable()

        // Package uses generic "Session Replay Log" header
        #expect(readable.contains("Session Replay Log"))
        #expect(readable.contains("Events:"))
    }

    @Test("SessionRecorder can be disabled")
    func recorderCanBeDisabled() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.setEnabled(false)
        let countBefore = await recorder.events.count

        await recorder.record(.tap, action: ActionInfo(gesture: .tap, targetId: "ignoredButton"))

        let countAfter = await recorder.events.count
        #expect(countAfter == countBefore)

        await recorder.setEnabled(true)
    }

    @Test("SessionRecorder redacts sensitive input")
    func recorderRedactsSensitiveInput() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        // Record with sensitive field name
        await recorder.recordInput(
            targetId: "passwordField",
            label: "Password",
            value: "secretPassword123"
        )

        // Find the event
        let events1 = await recorder.events
        let lastEvent = events1.last
        #expect(lastEvent?.action?.inputValue == "[REDACTED]")

        // Non-sensitive field should not be redacted
        await recorder.recordInput(
            targetId: "usernameField",
            label: "Username",
            value: "john@example.com"
        )

        let events2 = await recorder.events
        let lastEvent2 = events2.last
        #expect(lastEvent2?.action?.inputValue == "john@example.com")
    }

    @Test("SessionRecorder tracks total events even after buffer overflow")
    func recorderTracksTotalEvents() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        let originalMax = await recorder.maxEvents
        await recorder.setMaxEvents(5)

        for _ in 0..<10 {
            await recorder.record(.tap, action: ActionInfo(gesture: .tap, targetId: "test"))
        }

        let events = await recorder.events
        let totalRecorded = await recorder.totalEventsRecorded
        #expect(events.count == 5)
        #expect(totalRecorded >= 10)

        await recorder.setMaxEvents(originalMax)
    }
}

// MARK: - Network Tracking Tests

@Suite("Network Tracking Tests", .serialized)
struct NetworkTrackingTests {

    @Test("recordNetworkStart captures service and operation")
    func networkStartCapture() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordNetworkStart(
            service: "Jira",
            operation: "fetchIssues",
            params: ["project": "MEDIA"]
        )

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.type == .networkStart)
        #expect(lastEvent?.context["service"] == "Jira")
        #expect(lastEvent?.context["operation"] == "fetchIssues")
        #expect(lastEvent?.context["project"] == "MEDIA")
    }

    @Test("recordNetworkResult captures success with duration")
    func networkResultSuccess() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordNetworkResult(
            service: "GitHub",
            operation: "listPRs",
            success: true,
            summary: "Loaded 15 PRs",
            duration: 0.85
        )

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.type == .networkSuccess)
        #expect(lastEvent?.result?.success == true)
        #expect(lastEvent?.result?.summary == "Loaded 15 PRs")
        #expect(lastEvent?.result?.duration == 0.85)
    }

    @Test("recordNetworkResult captures failure with error")
    func networkResultFailure() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordNetworkResult(
            service: "Bitrise",
            operation: "triggerBuild",
            success: false,
            summary: "Failed",
            duration: 2.0,
            errorMessage: "Authentication failed"
        )

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.type == .networkFailure)
        #expect(lastEvent?.result?.success == false)
        #expect(lastEvent?.result?.errorMessage == "Authentication failed")
    }
}

// MARK: - AI Tracking Tests

@Suite("AI Tracking Tests", .serialized)
struct AITrackingTests {

    @Test("recordAIStart captures provider and operation")
    func aiStartCapture() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordAIStart(provider: "Claude", operation: "generateSummary")

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.type == .aiStart)
        #expect(lastEvent?.context["provider"] == "Claude")
        #expect(lastEvent?.context["operation"] == "generateSummary")
    }

    @Test("recordAIResult captures success with tokens")
    func aiResultSuccess() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordAIResult(
            provider: "FoundationModels",
            operation: "generateSummary",
            success: true,
            summary: "Generated summary",
            duration: 3.2,
            tokenCount: 450
        )

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.type == .aiComplete)
        #expect(lastEvent?.result?.success == true)
        #expect(lastEvent?.context["tokens"] == "450")
    }
}

// MARK: - AppScreen Tests

@Suite("AppScreen Tests")
struct AppScreenTests {

    @Test("Dashboard screen has correct properties")
    func dashboardScreen() {
        let screen = AppScreen.dashboard

        #expect(screen.name == "Dashboard")
        #expect(screen.route == ["Dashboard"])
        #expect(screen.displayData.isEmpty)
    }

    @Test("SavedQuery GitHub type has correct displayData")
    func savedQueryGitHubType() {
        let screen = AppScreen.savedQuery(name: "Open PRs", type: .github)

        #expect(screen.name == "SavedQuery:Open PRs")
        #expect(screen.displayData["queryType"] == "GitHub")
    }

    @Test("ReviewedPRs screen has correct name and route")
    func reviewedPRsScreen() {
        let screen = AppScreen.reviewedPRs

        #expect(screen.name == "ReviewedPRsList")
        #expect(screen.route == ["Dashboard", "ReviewedPRsList"])
        #expect(screen.displayData.isEmpty)
    }

    @Test("ReviewedPR detail captures prNumber and repo")
    func reviewedPRDetailScreen() {
        let screen = AppScreen.reviewedPR(prNumber: "456", repo: "owner/repo")

        #expect(screen.name == "ReviewedPRDetail")
        #expect(screen.route == ["Dashboard", "ReviewedPRsList", "ReviewedPR:456"])
        #expect(screen.displayData["prNumber"] == "456")
        #expect(screen.displayData["repo"] == "owner/repo")
    }
}

// MARK: - GitHubScreen Tests

@Suite("GitHubScreen Tests")
struct GitHubScreenTests {

    @Test("GitHub query screen has correct name")
    func githubQueryScreen() {
        let screen = AppScreen.github(.query)

        #expect(screen.name == "GitHubQuery")
        #expect(screen.route == ["Dashboard", "GitHub", "Query"])
    }

    @Test("GitHub results screen has correct name")
    func githubResultsScreen() {
        let screen = AppScreen.github(.results)

        #expect(screen.name == "GitHubResults")
    }

    @Test("GitHub detail screen captures prNumber and repo")
    func githubDetailScreenWithPR() {
        let screen = AppScreen.github(.detail(prNumber: 789, repo: "org/project"))

        #expect(screen.name == "GitHubDetail")
        #expect(screen.displayData["prNumber"] == "789")
        #expect(screen.displayData["repo"] == "org/project")
    }

    @Test("PR review screen has correct name and displayData")
    func prReviewScreenWithPR() {
        let screen = AppScreen.github(.prReview(prNumber: 123, repo: "owner/repo"))

        #expect(screen.name == "PRReview")
        #expect(screen.route == ["Dashboard", "GitHub", "PRReview"])
        #expect(screen.displayData["prNumber"] == "123")
        #expect(screen.displayData["repo"] == "owner/repo")
    }
}

// MARK: - SettingsScreen Tests

@Suite("SettingsScreen Tests")
struct SettingsScreenTests {

    @Test("Settings main screen has correct name and route")
    func settingsMainScreen() {
        let screen = AppScreen.settings(.main)

        #expect(screen.name == "Settings")
        #expect(screen.route == ["Settings"])
    }

    @Test("Settings credentials screen has correct name and route")
    func settingsCredentialsScreen() {
        let screen = AppScreen.settings(.credentials)

        #expect(screen.name == "Settings/Credentials")
        #expect(screen.route == ["Settings", "Credentials"])
    }

    @Test("All settings tabs have unique names and proper routes")
    func settingsAllTabs() {
        let tabs: [AppScreen.SettingsScreen] = [.main, .credentials, .repositories, .general, .review, .watch, .health, .insights, .debug, .about]
        var names = Set<String>()

        for tab in tabs {
            let screen = AppScreen.settings(tab)
            // Name should be unique
            #expect(!names.contains(screen.name), "Duplicate name: \(screen.name)")
            names.insert(screen.name)

            // Route should start with "Settings"
            #expect(screen.route.first == "Settings", "Route should start with Settings: \(screen.name)")
        }

        #expect(names.count == tabs.count, "Every settings screen should have its own name")
    }
}

// MARK: - AppAction Tests

@Suite("AppAction Tests")
struct AppActionTests {

    @Test("Navigation actions have expected ids and labels")
    func navigationActions() {
        #expect(AppAction.navigateBack.id == "nav.back")
        #expect(AppAction.navigateBack.label == "Back")

        #expect(AppAction.navigateForward.id == "nav.forward")
        #expect(AppAction.navigateForward.label == "Forward")

        #expect(AppAction.toggleSidebar.id == "nav.toggleSidebar")
    }

    @Test("Sidebar selection includes name in id and label")
    func sidebarSelectionWithName() {
        let action = AppAction.selectSidebarItem(name: "Team Status")

        #expect(action.id == "nav.sidebar.Team Status")
        #expect(action.label == "Team Status")
    }

    @Test("GitHub actions have github prefix in id")
    func githubActions() {
        let actions: [AppAction] = [
            .executeGitHubQuery,
            .loadMorePRs,
            .selectPR(number: 123),
            .saveGitHubQuery,
            .deleteGitHubQuery(name: "Test")
        ]

        for action in actions {
            #expect(action.id.hasPrefix("github."), "Action should have github prefix: \(action.id)")
        }
    }

    @Test("PR review actions include prNumber in id and label")
    func prReviewActionsWithData() {
        let action = AppAction.startPRReview(prNumber: 456)

        #expect(action.id == "review.start.456")
        #expect(action.label == "Review PR #456")
    }

    @Test("Summary actions have summary prefix in id")
    func summaryActions() {
        let actions: [AppAction] = [
            .generateSummary,
            .regenerateSummary,
            .copyToClipboard,
            .copySummaryAsSlack
        ]

        for action in actions {
            #expect(action.id.hasPrefix("summary."), "Action should have summary prefix: \(action.id)")
        }
    }

    @Test("Settings actions include service name")
    func settingsActionsWithService() {
        let saveAction = AppAction.saveCredentials(service: "Jira")
        #expect(saveAction.id == "settings.saveCredentials.Jira")
        #expect(saveAction.label == "Save Jira Credentials")

        let testAction = AppAction.testConnection(service: "GitHub")
        #expect(testAction.id == "settings.testConnection.GitHub")
        #expect(testAction.label == "Test GitHub Connection")
    }

    @Test("Debug actions have debug prefix")
    func debugActions() {
        let actions: [AppAction] = [
            .copySessionLogs,
            .clearSessionLogs,
            .exportSessionJSONL
        ]

        for action in actions {
            #expect(action.id.hasPrefix("debug."), "Action should have debug prefix: \(action.id)")
        }
    }

    @Test("All actions have non-nil labels")
    func allActionsHaveLabels() {
        let actions: [AppAction] = [
            .navigateBack,
            .executeGitHubQuery,
            .startPRReview(prNumber: 1),
            .generateSummary,
            .saveCredentials(service: "Test"),
            .copySessionLogs
        ]

        for action in actions {
            #expect(action.label != nil, "Action should have label: \(action.id)")
        }
    }

    @Test("Parameterless action ids are unique")
    func actionIdsAreUnique() {
        let actions: [AppAction] = [
            .navigateBack,
            .navigateForward,
            .toggleSidebar,
            .executeGitHubQuery,
            .loadMorePRs,
            .saveGitHubQuery,
            .cancelReview,
            .postReviewComment,
            .generateSummary,
            .regenerateSummary,
            .copyToClipboard,
            .copySummaryAsSlack,
            .addRepository,
            .copySessionLogs,
            .clearSessionLogs,
            .exportSessionJSONL
        ]

        var ids = Set<String>()
        for action in actions {
            #expect(!ids.contains(action.id), "Duplicate action id: \(action.id)")
            ids.insert(action.id)
        }
    }
}

// MARK: - TrackableScreen Protocol Tests

@Suite("TrackableScreen Protocol Tests", .serialized)
struct TrackableScreenProtocolTests {

    @Test("AppScreen updates recorder currentScreen")
    func appScreenUpdatesRecorder() async {
        let recorder = SessionRecorder.shared
        await recorder.updateScreen(AppScreen.dashboard)

        let currentScreen = await recorder.currentScreen
        #expect(currentScreen.name == "Dashboard")
    }

    @Test("Nested screen updates recorder with correct name and route")
    func nestedScreenUpdatesRecorder() async {
        let recorder = SessionRecorder.shared
        await recorder.updateScreen(AppScreen.settings(.debug))

        let currentScreen = await recorder.currentScreen
        #expect(currentScreen.name == "Settings/Debug")
        #expect(currentScreen.route == ["Settings", "Debug"])
    }

    @Test("AppScreen converts to valid ScreenSnapshot")
    func screenSnapshotConversion() {
        let screen = AppScreen.dashboard
        let snapshot = screen.toSnapshot()

        #expect(snapshot.name == "Dashboard")
        #expect(snapshot.route == ["Dashboard"])
    }

    @Test("DisplayData is preserved in snapshot conversion")
    func screenWithDisplayDataPreserved() {
        let screen = AppScreen.github(.detail(prNumber: 999, repo: "test/repo"))
        let snapshot = screen.toSnapshot()

        #expect(snapshot.displayData["prNumber"] == "999")
        #expect(snapshot.displayData["repo"] == "test/repo")
    }
}

// MARK: - TrackableAction Protocol Tests

@Suite("TrackableAction Protocol Tests", .serialized)
struct TrackableActionProtocolTests {

    @Test("AppAction records tap event")
    func appActionRecordsTap() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordTap(AppAction.generateSummary)

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.type == .tap)
        #expect(lastEvent?.action?.targetId == "summary.generate")
    }

    @Test("AppAction converts to valid ActionInfo")
    func actionInfoConversion() {
        let action = AppAction.copyToClipboard
        let info = action.toActionInfo()

        #expect(info.targetId == "summary.copy")
        #expect(info.targetLabel == "Copy")
        #expect(info.gesture == .tap)
    }

    @Test("Action with parameter records correct targetId")
    func actionWithParameterRecordsTap() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordTap(AppAction.selectPR(number: 123))

        let events = await recorder.events
        let lastEvent = events.last
        #expect(lastEvent?.action?.targetId == "github.selectPR.123")
        #expect(lastEvent?.action?.targetLabel == "PR #123")
    }
}

// MARK: - Backward Compatibility Tests

@Suite("Backward Compatibility Tests", .serialized)
struct BackwardCompatibilityTests {

    @Test("String screen still works via protocol conformance")
    func stringScreenStillWorks() async {
        let recorder = SessionRecorder.shared
        await recorder.updateScreen("LegacyScreen")

        let currentScreen = await recorder.currentScreen
        #expect(currentScreen.name == "LegacyScreen")
    }

    @Test("String screen appears correctly in JSONL export")
    func stringScreenInJSONL() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.updateScreen("OldStyleScreen")
        await recorder.record(.screenView)

        let jsonl = await recorder.exportJSONL()
        #expect(jsonl.contains("OldStyleScreen"))
    }

    @Test("Type-safe and string screens coexist in export")
    func typeSafeAndStringScreensCoexist() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        // Record with type-safe (pass screen directly to record)
        await recorder.record(.screenView, screen: AppScreen.dashboard.toSnapshot())

        // Record with string-based screen
        await recorder.record(.screenView, screen: ScreenSnapshot(name: "LegacyView"))

        // Record with type-safe again
        await recorder.record(.screenView, screen: AppScreen.settings(.debug).toSnapshot())

        let jsonl = await recorder.exportJSONL()
        #expect(jsonl.contains("Dashboard"))
        #expect(jsonl.contains("LegacyView"))
        // JSON escapes / as \/ so check for escaped version
        #expect(jsonl.contains("Settings\\/Debug") || jsonl.contains("Settings/Debug"))
    }
}

// MARK: - JSONL Export Tests

@Suite("JSONL Export Tests", .serialized)
struct JSONLExportTests {

    @Test("AppScreen name appears in JSONL export")
    func appScreenInJSONLContainsName() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.updateScreen(AppScreen.github(.results))
        await recorder.record(.screenView)

        let jsonl = await recorder.exportJSONL()
        #expect(jsonl.contains("GitHubResults"))
    }

    @Test("Route array is properly serialized in JSONL")
    func appScreenInJSONLContainsRoute() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.updateScreen(AppScreen.github(.query))
        await recorder.record(.screenView)

        let jsonl = await recorder.exportJSONL()
        #expect(jsonl.contains("Dashboard"))
        #expect(jsonl.contains("GitHub"))
        #expect(jsonl.contains("Query"))
    }

    @Test("DisplayData dictionary appears in JSONL")
    func appScreenInJSONLContainsDisplayData() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.updateScreen(AppScreen.github(.detail(prNumber: 999, repo: "owner/repo")))
        await recorder.record(.screenView)

        let jsonl = await recorder.exportJSONL()
        #expect(jsonl.contains("999"))
        #expect(jsonl.contains("prNumber"))
    }

    @Test("AppAction id appears in JSONL")
    func appActionInJSONLContainsId() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.recordTap(AppAction.generateSummary)

        let jsonl = await recorder.exportJSONL()
        #expect(jsonl.contains("summary.generate"))
    }

    @Test("JSONL roundtrip preserves type-safe data")
    func jsonlRoundtripPreservesTypeSafeData() async {
        let recorder = SessionRecorder.shared
        await recorder.clear()

        await recorder.updateScreen(AppScreen.reviewedPR(prNumber: "777", repo: "org/project"))
        await recorder.record(.screenView)

        let jsonl = await recorder.exportJSONL()
        let events = SessionRecorder.parseJSONL(jsonl)

        #expect(events.count >= 1)

        let screenEvent = events.first { $0.type == .screenView }
        #expect(screenEvent?.screen.name == "ReviewedPRDetail")
        #expect(screenEvent?.screen.displayData["prNumber"] == "777")
        #expect(screenEvent?.screen.displayData["repo"] == "org/project")
    }
}
