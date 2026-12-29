import Testing
import Foundation
@testable import SessionReplayKit

@Suite("SessionReplayKit Tests")
struct SessionReplayKitTests {

    // MARK: - Core Types Tests

    @Test("EventType has all expected cases")
    func eventTypeHasAllCases() {
        #expect(EventType.allCases.count > 0)
        #expect(EventType.appLaunch.rawValue == "appLaunch")
        #expect(EventType.screenView.rawValue == "screenView")
        #expect(EventType.tap.rawValue == "tap")
        #expect(EventType.networkSuccess.rawValue == "networkSuccess")
    }

    @Test("ScreenSnapshot initializes with defaults")
    func screenSnapshotDefaults() {
        let snapshot = ScreenSnapshot(name: "Test")
        #expect(snapshot.name == "Test")
        #expect(snapshot.route.isEmpty)
        #expect(snapshot.displayData.isEmpty)
        #expect(snapshot.uiState.isEmpty)
    }

    @Test("ScreenSnapshot unknown static property")
    func screenSnapshotUnknown() {
        #expect(ScreenSnapshot.unknown.name == "Unknown")
    }

    @Test("ActionInfo initializes correctly")
    func actionInfoInit() {
        let action = ActionInfo(gesture: .tap, targetId: "button1", targetLabel: "Submit")
        #expect(action.gesture == .tap)
        #expect(action.targetId == "button1")
        #expect(action.targetLabel == "Submit")
        #expect(action.inputValue == nil)
    }

    @Test("ResultInfo success factory")
    func resultInfoSuccess() {
        let result = ResultInfo.success("Loaded 10 items", duration: 1.5)
        #expect(result.success == true)
        #expect(result.summary == "Loaded 10 items")
        #expect(result.duration == 1.5)
        #expect(result.errorMessage == nil)
    }

    @Test("ResultInfo failure factory")
    func resultInfoFailure() {
        let result = ResultInfo.failure("Connection timeout", duration: 30.0)
        #expect(result.success == false)
        #expect(result.errorMessage == "Connection timeout")
    }

    // MARK: - ReplayEvent Tests

    @Test("ReplayEvent initializes with defaults")
    func replayEventInit() {
        let event = ReplayEvent(type: .screenView, screen: ScreenSnapshot(name: "Home"))
        #expect(event.type == .screenView)
        #expect(event.screen.name == "Home")
        #expect(event.action == nil)
        #expect(event.result == nil)
        #expect(event.context.isEmpty)
    }

    @Test("ReplayEvent JSONL encoding and decoding")
    func replayEventJSONLRoundtrip() {
        let event = ReplayEvent(
            type: .tap,
            screen: ScreenSnapshot(name: "Settings", route: ["Home", "Settings"]),
            action: ActionInfo(gesture: .tap, targetId: "saveButton", targetLabel: "Save"),
            context: ["key": "value"]
        )

        guard let jsonLine = event.toJSONLine() else {
            Issue.record("Failed to encode event to JSONL")
            return
        }

        guard let decoded = ReplayEvent.fromJSONLine(jsonLine) else {
            Issue.record("Failed to decode event from JSONL")
            return
        }

        #expect(decoded.type == event.type)
        #expect(decoded.screen.name == event.screen.name)
        #expect(decoded.action?.targetId == event.action?.targetId)
        #expect(decoded.context["key"] == "value")
    }

    @Test("ReplayEvent formatted output")
    func replayEventFormatted() {
        let event = ReplayEvent(
            type: .networkSuccess,
            screen: ScreenSnapshot(name: "Dashboard"),
            result: ResultInfo.success("Loaded 5 items", duration: 0.5)
        )

        let formatted = event.formatted()
        #expect(formatted.contains("NETWORKSUCCESS"))
        #expect(formatted.contains("✓"))
        #expect(formatted.contains("Loaded 5 items"))
    }

    // MARK: - Protocol Tests

    @Test("TrackableScreen String conformance")
    func trackableScreenString() {
        let screen: any TrackableScreen = "MyScreen"
        #expect(screen.name == "MyScreen")
        #expect(screen.route == ["MyScreen"])
        #expect(screen.displayData.isEmpty)
    }

    @Test("TrackableScreen toSnapshot")
    func trackableScreenToSnapshot() {
        let screen: any TrackableScreen = "TestScreen"
        let snapshot = screen.toSnapshot()
        #expect(snapshot.name == "TestScreen")
    }

    @Test("TrackableAction String conformance")
    func trackableActionString() {
        let action: any TrackableAction = "myAction"
        #expect(action.id == "myAction")
        #expect(action.label == nil)
        #expect(action.gesture == .tap)
    }

    @Test("TrackableAction toActionInfo")
    func trackableActionToActionInfo() {
        let action: any TrackableAction = "submitButton"
        let actionInfo = action.toActionInfo()
        #expect(actionInfo.targetId == "submitButton")
        #expect(actionInfo.gesture == .tap)
    }

    // MARK: - Custom TrackableScreen Example

    enum TestScreen: TrackableScreen {
        case home
        case settings(subsection: String)
        case detail(id: String)

        var name: String {
            switch self {
            case .home: return "Home"
            case .settings(let sub): return "Settings/\(sub)"
            case .detail: return "Detail"
            }
        }

        var route: [String] {
            switch self {
            case .home: return ["Home"]
            case .settings(let sub): return ["Home", "Settings", sub]
            case .detail: return ["Home", "Detail"]
            }
        }

        var displayData: [String: String] {
            switch self {
            case .detail(let id): return ["itemId": id]
            default: return [:]
            }
        }
    }

    @Test("Custom TrackableScreen enum")
    func customTrackableScreen() {
        let home = TestScreen.home
        #expect(home.name == "Home")
        #expect(home.route == ["Home"])

        let settings = TestScreen.settings(subsection: "Privacy")
        #expect(settings.name == "Settings/Privacy")
        #expect(settings.route == ["Home", "Settings", "Privacy"])

        let detail = TestScreen.detail(id: "item-123")
        #expect(detail.displayData["itemId"] == "item-123")
    }

    @Test("Lowering maxEvents trims the buffer to the newest events")
    func loweringMaxEventsTrimsBuffer() async {
        let recorder = SessionRecorder()
        for index in 0..<20 {
            await recorder.record(.tap, context: ["index": "\(index)"])
        }

        await recorder.setMaxEvents(5)
        var events = await recorder.events
        #expect(events.map { $0.context["index"] } == ["15", "16", "17", "18", "19"])

        await recorder.record(.tap, context: ["index": "20"])
        events = await recorder.events
        #expect(events.map { $0.context["index"] } == ["16", "17", "18", "19", "20"])

        await recorder.setMaxEvents(-3)
        #expect(await recorder.maxEvents == 0)
        #expect(await recorder.events.isEmpty)
    }
}
