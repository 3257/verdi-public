import AppKit
import ApplicationServices
import Foundation
import CoreGraphics

// A deliberately small JSON-lines accessibility driver. It owns no application state: the
// Python runner starts one instance and sends every action through this single connection.
struct Request: Decodable { let op: String; let match: Match?; let text: String?; let path: String?; let timeout: Double?; let window: String?; let id: Int? }
struct Match: Decodable { let identifier: String?; let label: String?; let role: String?; let value: String? }
// Replies carry the id of the request they answer. Without it a slow call leaves its reply in
// the pipe, and every later step reads the previous step's result, which surfaces as a failure
// attributed to the wrong step.
// `truncated` is true when a selector or tree walk stopped at its node limit, so the reply cannot
// prove that a match is unique or that an element is absent.
struct Reply: Encodable {
    // swiftlint:disable:next identifier_name
    let ok: Bool  // JSON key read by run.py
    let error: String?
    let matches: [[String: String]]?
    let value: String?
    var id: Int?
    var truncated: Bool?
}

func attribute(_ element: AXUIElement, _ name: String) -> Any? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func geometry(_ element: AXUIElement) -> (CGPoint, CGSize)? {
    guard let positionValue = attribute(element, kAXPositionAttribute),
          let sizeValue = attribute(element, kAXSizeAttribute) else { return nil }
    let positionAXValue = positionValue as! AXValue
    let sizeAXValue = sizeValue as! AXValue
    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionAXValue, .cgPoint, &position), AXValueGetValue(sizeAXValue, .cgSize, &size) else { return nil }
    return (position, size)
}
func text(_ value: Any?) -> String { value.map { "\($0)" } ?? "" }
func details(_ element: AXUIElement) -> [String: String] {
    ["role": text(attribute(element, kAXRoleAttribute)),
     "identifier": text(attribute(element, "AXIdentifier")),
     "label": text(attribute(element, kAXTitleAttribute).flatMap { $0 as? String } ?? attribute(element, kAXDescriptionAttribute)),
     "value": text(attribute(element, kAXValueAttribute))]
}
func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func parent(_ element: AXUIElement) -> AXUIElement? { guard let value = attribute(element, kAXParentAttribute) else { return nil }; return (value as! AXUIElement) }
func boundedWalk(_ root: AXUIElement, limit: Int = 2000) -> (elements: [AXUIElement], truncated: Bool) {
    var output = [AXUIElement](), queue = [root]
    while !queue.isEmpty && output.count < limit { let next = queue.removeFirst(); output.append(next); queue += children(next) }
    return (output, !queue.isEmpty)
}
func walk(_ root: AXUIElement, limit: Int = 2000) -> [AXUIElement] { boundedWalk(root, limit: limit).elements }
/// Set when a selector walk in the current request stopped at its node limit.
nonisolated(unsafe) var selectorWalkTruncated = false
func same(_ got: String, _ expected: String?) -> Bool { expected == nil || got == expected! }
func matches(_ element: AXUIElement, _ match: Match) -> Bool {
    let item = details(element)
    return same(item["identifier"] ?? "", match.identifier) && same(item["label"] ?? "", match.label) && same(item["role"] ?? "", match.role) && same(item["value"] ?? "", match.value)
}
/// Id of the request being served, echoed into its reply.
nonisolated(unsafe) var currentRequestID: Int?
func printReply(_ reply: Reply) {
    var reply = reply
    reply.id = currentRequestID
    if selectorWalkTruncated { reply.truncated = true }
    let data = try! JSONEncoder().encode(reply)
    print(String(data: data, encoding: .utf8)!)
    fflush(stdout)
}

let args = CommandLine.arguments
// Accessibility actions work on a background app: pressing, selecting, reading and setting
// values need no focus. Only real keyboard and mouse events do, so with --no-activate the
// driver never fronts the app and substitutes value-setting for typed keys.
let allowActivation = !args.contains("--no-activate")
guard let bundleIndex = args.firstIndex(of: "--bundle"), args.indices.contains(bundleIndex + 1) else { fputs("missing --bundle\n", stderr); exit(64) }
let bundleID = args[bundleIndex + 1]
// ScreenCaptureKit needs a WindowServer connection even though this helper has no UI.
let helperApplication = NSApplication.shared
guard AXIsProcessTrusted() else { fputs("Accessibility permission is not granted to this driver. Enable it in System Settings > Privacy & Security > Accessibility.\n", stderr); exit(77) }
let app: NSRunningApplication
let ownsApp: Bool
if let existing = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) { app = existing; ownsApp = false }
else if let appIndex = args.firstIndex(of: "--app"), args.indices.contains(appIndex + 1) {
    // Background runs must never activate the app, even briefly during startup.
    let url = URL(fileURLWithPath: args[appIndex + 1]); let config = NSWorkspace.OpenConfiguration(); config.activates = allowActivation; config.arguments = ["-watch.enabled", "NO", "-NSAppSleepDisabled", "YES", "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
    if let index = args.firstIndex(of: "--launch-arguments"), args.indices.contains(index + 1),
       let data = args[index + 1].data(using: .utf8),
       let launchArguments = try? JSONDecoder().decode([String].self, from: data) {
        config.arguments += launchArguments
    }
    var launched: NSRunningApplication?; let sem = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: url, configuration: config) { value, _ in launched = value; sem.signal() }
    _ = sem.wait(timeout: .now() + 10)
    guard let value = launched else { fputs("launch failed\n", stderr); exit(70) }; app = value; ownsApp = true
} else { fputs("app not running\n", stderr); exit(69) }

let application = AXUIElementCreateApplication(app.processIdentifier)
// Whoever was working before this run gets the front again when it ends.
let previouslyActive = NSWorkspace.shared.frontmostApplication
if allowActivation { app.activate() }
/// The app's window, waiting briefly when accessibility reports none.
///
/// A busy main thread makes accessibility requests time out, and the app then looks like it has
/// no windows at all. Backgrounded it is worse, because App Nap stretches the same work out.
/// Launching with app sleep disabled removes most of it; this covers the rest rather than
/// failing a step over a stall.
func appWindow(named requested: String = "main") throws -> AXUIElement {
    if let found = try? locateWindow(named: requested) { return found }
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        if let found = try? locateWindow(named: requested) { return found }
    }
    return try locateWindow(named: requested)
}

/// What the app calls itself on screen: its window titles, its Dock item and its menu in the
/// menu bar. Not the process name, which is the executable, now Verdi, nor the bundle id,
/// which is com.verdi.app and identifies the app to macOS.
private let appDisplayName = "Verdi"

private func locateWindow(named requested: String) throws -> AXUIElement {
    let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let title = requested == "settings" ? "\(appDisplayName) Settings" : appDisplayName
    // A review's diff window is titled with its PR number, "#12 Title"
    if requested == "diff" {
        let diffs = windows.filter {
            text(attribute($0, kAXRoleAttribute)) == "AXWindow" && text(attribute($0, kAXTitleAttribute)).hasPrefix("#")
        }
        if diffs.count == 1 { return diffs[0] }
        let message = "expected exactly one diff window; found \(diffs.count)"
        throw NSError(domain: "AXDriver", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    let candidates = windows.filter { text(attribute($0, kAXRoleAttribute)) == "AXWindow" && text(attribute($0, kAXTitleAttribute)) == title }
    if candidates.count == 1 { return candidates[0] }
    // Full-screen windows can temporarily omit their AX title. The app normally owns one
    // main window, so use it as a stable fallback while keeping Settings strict.
    if requested == "main" {
        let regular = windows.filter { text(attribute($0, kAXRoleAttribute)) == "AXWindow" }
        if regular.count == 1 { return regular[0] }
    }
    throw NSError(domain: "AXDriver", code: 1, userInfo: [NSLocalizedDescriptionKey: "expected exactly one \(title) window; found \(candidates.count)"])
}
let launchDeadline = Date().addingTimeInterval(10)
while (try? appWindow()) == nil && Date() < launchDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
// Window lifecycle tests can leave the fixture's last window closed. Recover only a process
// this driver launched, using the same New Window command as the XCTest setup. Never reopen
// an attached user's window, or treat a terminated process as a recoverable launch.
if allowActivation && ownsApp && !app.isTerminated && (attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []).isEmpty {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: down)
        event?.flags = .maskCommand
        event?.postToPid(app.processIdentifier)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
}
// The window is up; from here every action is an accessibility call, which needs no focus.
guard (try? appWindow()) != nil else {
    var rawWindows: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows)
    let windows = (rawWindows as? [AXUIElement] ?? []).map(details)
    fputs("Verdi window unavailable: pid=\(app.processIdentifier), AXWindows status=\(status.rawValue), windows=\(windows)\n", stderr)
    if ownsApp { app.terminate() }
    exit(71)
}
/// "x,y,width,height" of an element in screen points, or nil when the app does not report them.
func frameString(of element: AXUIElement) -> String? {
    var positionValue: CFTypeRef?; var sizeValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success else { return nil }
    var point = CGPoint.zero; var size = CGSize.zero
    AXValueGetValue(positionValue as! AXValue, .cgPoint, &point); AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    return "\(Int(point.x)),\(Int(point.y)),\(Int(size.width)),\(Int(size.height))"
}
/// The name of a SwiftUI custom action from its listed description, or nil for a standard action.
func customActionName(_ listed: String) -> String? {
    guard let first = listed.split(separator: "\n").first, first.hasPrefix("Name:") else { return nil }
    return String(first.dropFirst("Name:".count))
}
func selectorWalk(window: String?) throws -> [AXUIElement] {
    let walked = boundedWalk(window == "app" ? application : try appWindow(named: window ?? "main"))
    if walked.truncated { selectorWalkTruncated = true }
    return walked.elements
}
func locate(_ match: Match, window: String? = nil) throws -> AXUIElement {
    let found = try selectorWalk(window: window).filter { matches($0, match) }
    if found.count != 1 { throw NSError(domain: "AXDriver", code: 2, userInfo: [NSLocalizedDescriptionKey: "selector matched \(found.count) elements: \(match)"]) }
    return found[0]
}
func tree(_ window: String? = nil) -> [[String: String]] { (try? selectorWalk(window: window).map(details)) ?? [] }
func locateInApplication(_ label: String) throws -> AXUIElement {
    let menuBars = walk(application).filter { details($0)["role"] == "AXMenuBar" }
    let found = menuBars.flatMap { walk($0) }.filter { details($0)["label"] == label && details($0)["role"] == "AXMenuBarItem" }
    if found.count != 1 { throw NSError(domain: "AXDriver", code: 14, userInfo: [NSLocalizedDescriptionKey: "application selector \(label) matched \(found.count) elements"]) }
    return found[0]
}

while let line = readLine() {
    do {
        let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
        currentRequestID = request.id
        selectorWalkTruncated = false
        switch request.op {
        case "session": printReply(Reply(ok: true, error: nil, matches: [["pid": String(app.processIdentifier), "owned": String(ownsApp)]], value: String(app.processIdentifier)))
        case "is-active":
            printReply(Reply(ok: true, error: nil, matches: nil, value: String(app.isActive)))
        case "activate":
            if allowActivation { app.activate() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            printReply(Reply(ok: true, error: nil, matches: nil, value: nil))
        case "window-geometry":
            let target = try appWindow(named: request.window ?? "main")
            guard let (origin, size) = geometry(target) else { throw NSError(domain: "AXDriver", code: 9, userInfo: [NSLocalizedDescriptionKey: "Verdi window bounds unavailable"]) }
            printReply(Reply(ok: true, error: nil, matches: [["x": String(describing: origin.x), "y": String(describing: origin.y), "width": String(describing: size.width), "height": String(describing: size.height)]], value: nil))
        case "window-info":
            let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
            let matches = windows.compactMap { info -> [String: String]? in
                guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == Int(app.processIdentifier) else { return nil }
                let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
                return [
                    "id": String(describing: info[kCGWindowNumber as String] ?? ""),
                    "layer": String(describing: info[kCGWindowLayer as String] ?? ""),
                    "title": String(describing: info[kCGWindowName as String] ?? ""),
                    "x": String(describing: bounds["X"] ?? ""),
                    "y": String(describing: bounds["Y"] ?? ""),
                    "width": String(describing: bounds["Width"] ?? ""),
                    "height": String(describing: bounds["Height"] ?? "")
                ]
            }
            printReply(Reply(ok: true, error: nil, matches: matches, value: nil))
        case "tree": printReply(Reply(ok: true, error: nil, matches: tree(request.window), value: nil))
        case "dock-badge":
            // The Dock publishes each app's badge as AXStatusLabel on its dock item. Read-only:
            // the Dock is only inspected, never pressed. An empty value means no badge.
            guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
                throw NSError(domain: "AXDriver", code: 16, userInfo: [NSLocalizedDescriptionKey: "the Dock is not running"])
            }
            let dockApp = AXUIElementCreateApplication(dock.processIdentifier)
            let dockItems = walk(dockApp).filter { text(attribute($0, kAXRoleAttribute)) == "AXDockItem" }
            guard let item = dockItems.first(where: { text(attribute($0, kAXTitleAttribute)) == appDisplayName }) else {
                throw NSError(domain: "AXDriver", code: 16, userInfo: [NSLocalizedDescriptionKey: "no \(appDisplayName) item in the Dock; it lists \(dockItems.count) items"])
            }
            printReply(Reply(ok: true, error: nil, matches: [details(item)], value: text(attribute(item, "AXStatusLabel"))))
        case "menubar-extras":
            // The app's own status items. Read-only: the menu is never opened, because opening one
            // runs a nested tracking loop in the app that a background run must not leave behind.
            var items: [[String: String]] = []
            if let bar = attribute(application, "AXExtrasMenuBar") {
                items = children(bar as! AXUIElement).map { details($0) }
            }
            printReply(Reply(ok: true, error: nil, matches: items, value: String(items.count)))
        case "menu-items":
            // One menu bar menu, read without pressing it: opening a menu runs a nested tracking
            // loop inside the app, which a background run must never leave behind. AXEnabled is
            // what says whether an item would do anything, so it is reported beside the title,
            // together with the command character of its shortcut.
            guard let label = request.text else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "text is required"]) }
            let barItem = try locateInApplication(label)
            let rows = children(barItem)
                .filter { text(attribute($0, kAXRoleAttribute)) == "AXMenu" }
                .flatMap { children($0) }
                .map { child -> [String: String] in
                    var row = details(child)
                    row["enabled"] = text(attribute(child, kAXEnabledAttribute))
                    row["shortcut"] = text(attribute(child, "AXMenuItemCmdChar"))
                    return row
                }
            printReply(Reply(ok: true, error: nil, matches: rows, value: String(rows.count)))
        case "press-key":
            // One key to the app itself, for the keys a view handles rather than a control.
            // Foreground only: key events are delivered to the key window, so a background run
            // would drop them into whatever the operator is typing in.
            guard let name = request.text else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "text is required"]) }
            let keyCodes: [String: CGKeyCode] = [
                "down": 125, "up": 126, "left": 123, "right": 124,
                "space": 49, "return": 36, "delete": 51, "escape": 53,
                "e": 14, "i": 34, "j": 38, "k": 40
            ]
            guard let code = keyCodes[name] else {
                throw NSError(domain: "AXDriver", code: 17, userInfo: [NSLocalizedDescriptionKey: "unknown key \(name); knows \(keyCodes.keys.sorted().joined(separator: ", "))"])
            }
            guard allowActivation else {
                throw NSError(domain: "AXDriver", code: 17, userInfo: [NSLocalizedDescriptionKey: "press-key needs the front; run with --foreground"])
            }
            app.activate()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
                event.postToPid(app.processIdentifier)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            printReply(Reply(ok: true, error: nil, matches: nil, value: name))
        case "open-settings":
            let appMenu = try locateInApplication(appDisplayName)
            if allowActivation {
                guard AXUIElementPerformAction(appMenu, kAXPressAction as CFString) == .success else { throw NSError(domain: "AXDriver", code: 11, userInfo: [NSLocalizedDescriptionKey: "opening application menu failed"]) }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let settings = walk(appMenu).filter { details($0)["label"] == "Settings…" && details($0)["role"] == "AXMenuItem" }
            guard settings.count == 1 else { throw NSError(domain: "AXDriver", code: 12, userInfo: [NSLocalizedDescriptionKey: "Settings menu selector matched \(settings.count) elements"]) }
            guard AXUIElementPerformAction(settings[0], kAXPressAction as CFString) == .success else { throw NSError(domain: "AXDriver", code: 12, userInfo: [NSLocalizedDescriptionKey: "opening Settings failed"]) }; printReply(Reply(ok: true, error: nil, matches: [details(settings[0])], value: nil))
        case "close-settings":
            let controls = try walk(appWindow(named: "settings")).filter { text(attribute($0, kAXSubroleAttribute)) == "AXCloseButton" }
            guard controls.count == 1, AXUIElementPerformAction(controls[0], kAXPressAction as CFString) == .success else { throw NSError(domain: "AXDriver", code: 13, userInfo: [NSLocalizedDescriptionKey: "closing Settings failed"]) }; printReply(Reply(ok: true, error: nil, matches: nil, value: nil))
        case "wait-for", "assert-present":
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let deadline = Date().addingTimeInterval(request.timeout ?? 5)
            var found: AXUIElement?
            repeat { found = try? locate(match, window: request.window); if found != nil { break }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) } while Date() < deadline
            guard found != nil else { throw NSError(domain: "AXDriver", code: 4, userInfo: [NSLocalizedDescriptionKey: "not present: \(match)"]) }
            printReply(Reply(ok: true, error: nil, matches: [details(found!)], value: nil))
        case "wait-until-absent":
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let deadline = Date().addingTimeInterval(request.timeout ?? 5)
            while Date() < deadline {
                selectorWalkTruncated = false
                if try selectorWalk(window: request.window).filter({ matches($0, match) }).isEmpty {
                    printReply(Reply(ok: true, error: nil, matches: nil, value: nil)); break
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            if Date() >= deadline { throw NSError(domain: "AXDriver", code: 15, userInfo: [NSLocalizedDescriptionKey: "still present: \(match)"]) }
        case "click":
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let target = try locate(match, window: request.window); guard AXUIElementPerformAction(target, kAXPressAction as CFString) == .success else { throw NSError(domain: "AXDriver", code: 5, userInfo: [NSLocalizedDescriptionKey: "AXPress failed for \(details(target))"]) }; printReply(Reply(ok: true, error: nil, matches: [details(target)], value: nil))
        case "select":
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let target = try locate(match, window: request.window); var row: AXUIElement? = target
            while let candidate = row, text(attribute(candidate, kAXRoleAttribute)) != "AXRow" { row = parent(candidate) }
            guard let selectedRow = row else { throw NSError(domain: "AXDriver", code: 5, userInfo: [NSLocalizedDescriptionKey: "no enclosing AXRow for \(details(target))"]) }
            let result = AXUIElementSetAttributeValue(selectedRow, kAXSelectedAttribute as CFString, true as CFTypeRef)
            guard result == .success || AXUIElementPerformAction(selectedRow, kAXPressAction as CFString) == .success else { throw NSError(domain: "AXDriver", code: 5, userInfo: [NSLocalizedDescriptionKey: "selecting row failed for \(details(target))"]) }
            printReply(Reply(ok: true, error: nil, matches: [details(selectedRow)], value: nil))
        case "type":
            guard let match = request.match, let input = request.text else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match and text are required"]) }
            let target = try locate(match, window: request.window); guard AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, input as CFTypeRef) == .success else { throw NSError(domain: "AXDriver", code: 6, userInfo: [NSLocalizedDescriptionKey: "setting value failed"] ) }; printReply(Reply(ok: true, error: nil, matches: [details(target)], value: input))
        case "enter-text":
            guard let match = request.match, let input = request.text else { throw NSError(domain: "AXDriver", code: 3) }
            guard allowActivation else {
                // Keyboard events are delivered to the key window, so real typing needs the
                // front. Taking it would drop the operator's own keystrokes into this app, so
                // the field's value is set instead. Every assertion after this still runs; only
                // the delivery differs, and the report says so.
                let target = try locate(match, window: request.window)
                guard AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, input as CFTypeRef) == .success else {
                    throw NSError(domain: "AXDriver", code: 6, userInfo: [NSLocalizedDescriptionKey: "setting value failed"])
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                printReply(Reply(ok: true, error: nil, matches: [details(target)], value: input))
                break
            }
            app.activate()
            let target = try locate(match, window: request.window)
            guard AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { throw NSError(domain: "AXDriver", code: 6, userInfo: [NSLocalizedDescriptionKey: "cannot focus text field"]) }
            func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
                    event.flags = flags
                    event.postToPid(app.processIdentifier)
                }
            }
            key(0, flags: .maskCommand)
            key(51)
            if !input.isEmpty {
                let characters = Array(input.utf16)
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
                event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
                event.postToPid(app.processIdentifier)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            printReply(Reply(ok: true, error: nil, matches: [details(target)], value: nil))
        case "assert-value":
            guard let match = request.match, let expected = request.text else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match and text are required"]) }; let actual = text(attribute(try locate(match, window: request.window), kAXValueAttribute)); guard actual == expected else { throw NSError(domain: "AXDriver", code: 7, userInfo: [NSLocalizedDescriptionKey: "expected value \(expected), got \(actual)"]) }; printReply(Reply(ok: true, error: nil, matches: nil, value: actual))
        case "scroll":
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let target = try locate(match, window: request.window)
            let scrollBars = walk(target).filter { text(attribute($0, kAXRoleAttribute)) == "AXScrollBar" }
            guard let scrollBar = scrollBars.first else {
                throw NSError(domain: "AXDriver", code: 8, userInfo: [NSLocalizedDescriptionKey: "scroll area has no scrollbar"])
            }
            let before = (attribute(scrollBar, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0
            let next = min(1, max(before + 0.5, 0.5))
            let result = AXUIElementSetAttributeValue(scrollBar, kAXValueAttribute as CFString, NSNumber(value: next))
            guard result == .success else {
                throw NSError(domain: "AXDriver", code: 8, userInfo: [NSLocalizedDescriptionKey: "setting scrollbar value failed: \(result.rawValue)"])
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let after = (attribute(scrollBar, kAXValueAttribute) as? NSNumber)?.doubleValue ?? before
            guard after > before else {
                throw NSError(domain: "AXDriver", code: 8, userInfo: [NSLocalizedDescriptionKey: "scrollbar did not move: \(before) -> \(after)"])
            }
            printReply(Reply(ok: true, error: nil, matches: [details(target)], value: "\(before) -> \(after)"))
        case "click-point":
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let target = try locate(match, window: request.window)
            guard let (origin, size) = geometry(target), size.width > 0, size.height > 0 else {
                throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "no bounds for \(details(target))"])
            }
            let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
            if allowActivation { app.activate() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            // AppKit hit-tests against the real cursor, so a click delivered straight to the
            // process lands nowhere. Warp the cursor and post through the HID tap instead, then
            // put the pointer back: a run should not leave someone's cursor across the screen.
            let cursorBefore = CGEvent(source: nil)?.location
            CGWarpMouseCursorPosition(point)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            for phase in [CGEventType.leftMouseDown, CGEventType.leftMouseUp] {
                guard let event = CGEvent(mouseEventSource: nil, mouseType: phase, mouseCursorPosition: point, mouseButton: .left) else {
                    throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "could not build a mouse event"])
                }
                if allowActivation {
                    event.post(tap: .cghidEventTap)
                } else {
                    // To the process, not the session: the front stays where the operator left it
                    event.postToPid(app.processIdentifier)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            if let cursorBefore {
                CGWarpMouseCursorPosition(cursorBefore)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            printReply(Reply(ok: true, error: nil, matches: [details(target)], value: "\(Int(point.x)),\(Int(point.y))"))
        case "drag-sheet":
            guard let match = request.match, let delta = Double(request.text ?? ""), delta != 0 else {
                throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match and nonzero vertical delta are required"])
            }
            let target = try locate(match, window: request.window)
            guard let (origin, size) = geometry(target), size.width > 0, size.height > 0 else {
                throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "no bounds for \(details(target))"])
            }
            // SwiftUI's presentation drag indicator sits just above the sheet content. Drag from
            // its center rather than an edge-resize affordance, which detent-based sheets do not use.
            let start = CGPoint(x: origin.x + size.width / 2, y: origin.y - 8)
            let cursorBefore = CGEvent(source: nil)?.location
            if allowActivation { app.activate() }
            CGWarpMouseCursorPosition(start)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            func post(_ phase: CGEventType, at point: CGPoint) throws {
                guard let event = CGEvent(mouseEventSource: nil, mouseType: phase, mouseCursorPosition: point, mouseButton: .left) else {
                    throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "could not build a drag event"])
                }
                if allowActivation { event.post(tap: .cghidEventTap) }
                else { event.postToPid(app.processIdentifier) }
            }
            try post(.leftMouseDown, at: start)
            for index in 1...12 {
                let progress = CGFloat(index) / 12
                try post(.leftMouseDragged, at: CGPoint(x: start.x, y: start.y + CGFloat(delta) * progress))
                RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            }
            let end = CGPoint(x: start.x, y: start.y + CGFloat(delta))
            try post(.leftMouseUp, at: end)
            if let cursorBefore { CGWarpMouseCursorPosition(cursorBefore) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            printReply(Reply(ok: true, error: nil, matches: [details(target)], value: "\(delta)"))
        case "release-focus":
            if let previouslyActive, previouslyActive.processIdentifier != app.processIdentifier {
                previouslyActive.activate()
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            printReply(Reply(ok: true, error: nil, matches: nil, value: previouslyActive?.localizedName))
        case "perform-action":
            // A named accessibility action: no cursor, no focus, exactly what assistive
            // technology would invoke.
            guard let match = request.match, let action = request.text else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match and text are required"]) }
            let target = try locate(match, window: request.window)
            var names: CFArray?
            AXUIElementCopyActionNames(target, &names)
            let available = (names as? [String]) ?? []
            // A custom action from SwiftUI is listed as its whole description, for example
            // "Name:Open in diff\nTarget:0x0\nSelector:(null)". Only its Name line is compared,
            // and exactly: matching anywhere in the description made "Select" hit "Selector:"
            // on the first custom action listed, so the wrong action was performed.
            guard let matched = available.first(where: { $0 == action || customActionName($0) == action }) else {
                throw NSError(domain: "AXDriver", code: 12, userInfo: [NSLocalizedDescriptionKey: "no action \(action) on \(details(target)); has \(available)"])
            }
            let outcome = AXUIElementPerformAction(target, matched as CFString)
            guard outcome == .success else {
                throw NSError(domain: "AXDriver", code: 12, userInfo: [NSLocalizedDescriptionKey: "action \(action) failed: \(outcome.rawValue)"])
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            printReply(Reply(ok: true, error: nil, matches: [details(target)], value: action))
        case "close-window":
            // The main window's own close button, so the app sees an ordinary close and not a kill.
            let window = try appWindow(named: request.window ?? "main")
            let controls = walk(window).filter { text(attribute($0, kAXSubroleAttribute)) == "AXCloseButton" }
            let closedWithButton = controls.count == 1
                && AXUIElementPerformAction(controls[0], kAXPressAction as CFString) == .success
            let closedWithWindowAction = !closedWithButton
                && AXUIElementPerformAction(window, "AXClose" as CFString) == .success
            guard closedWithButton || closedWithWindowAction else {
                throw NSError(domain: "AXDriver", code: 13, userInfo: [NSLocalizedDescriptionKey: "closing the window failed"])
            }
            printReply(Reply(ok: true, error: nil, matches: nil, value: nil))
        case "reopen":
            // The same reopen request a Dock click sends; the app decides whether a window comes back.
            guard let bundleURL = app.bundleURL else { throw NSError(domain: "AXDriver", code: 17, userInfo: [NSLocalizedDescriptionKey: "the app has no bundle URL"]) }
            let sem = DispatchSemaphore(value: 0); var launchError: Error?
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in launchError = error; sem.signal() }
            _ = sem.wait(timeout: .now() + 10)
            if let launchError { throw launchError }
            let deadline = Date().addingTimeInterval(request.timeout ?? 8)
            while (try? locateWindow(named: "main")) == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
            let windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { text(attribute($0, kAXRoleAttribute)) == "AXWindow" }
            printReply(Reply(ok: true, error: nil, matches: nil, value: String(windows.count)))
        case "frame":
            // Position and size of one element, in screen points: "x,y,width,height".
            guard let match = request.match else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "match is required"]) }
            let target = try locate(match, window: request.window)
            printReply(Reply(ok: true, error: nil, matches: [details(target)], value: frameString(of: target)))
        case "toolbar-frame":
            // The window's toolbar band, so a step can check that content starts below it.
            let toolbars = try walk(appWindow(named: request.window ?? "main")).filter { text(attribute($0, kAXRoleAttribute)) == "AXToolbar" }
            guard let toolbar = toolbars.first else { throw NSError(domain: "AXDriver", code: 18, userInfo: [NSLocalizedDescriptionKey: "the window has no toolbar"]) }
            printReply(Reply(ok: true, error: nil, matches: nil, value: frameString(of: toolbar)))
        case "window-count":
            // Never throws, unlike locating a window: it is for watching the count fall to zero.
            let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
            let real = windows.filter { text(attribute($0, kAXRoleAttribute)) == "AXWindow" }
            let titles = real.map { text(attribute($0, kAXTitleAttribute)) }
            printReply(Reply(ok: true, error: nil, matches: [["count": String(real.count), "titles": titles.joined(separator: "|"), "running": String(!app.isTerminated)]], value: String(real.count)))
        case "screenshot":
            guard let path = request.path else { throw NSError(domain: "AXDriver", code: 3, userInfo: [NSLocalizedDescriptionKey: "path is required"]) }
            let target = try appWindow(named: request.window ?? "main")
            let title = text(attribute(target, kAXTitleAttribute))
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.removeItem(at: url)
            if allowActivation {
                // Capture the composited window, including AppKit's sidebar and title bar.
                // cacheDisplay omits native vibrancy layers and can produce a blank sidebar.
                let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
                let ownWindows = windows.filter {
                    ($0[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == Int(app.processIdentifier)
                        && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
                }
                var candidates = ownWindows.filter { ($0[kCGWindowName as String] as? String) == title }
                // A window whose SwiftUI scene has its own title, such as the diff window, can carry
                // a different window-server name than its accessibility title. Its frame still
                // identifies it: both use top-left global coordinates.
                if candidates.count != 1, let (origin, size) = geometry(target) {
                    candidates = ownWindows.filter {
                        guard let bounds = $0[kCGWindowBounds as String] as? [String: Any],
                              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
                        return abs(rect.minX - origin.x) < 1 && abs(rect.minY - origin.y) < 1
                            && abs(rect.width - size.width) < 1 && abs(rect.height - size.height) < 1
                    }
                }
                guard candidates.count == 1, let number = candidates[0][kCGWindowNumber as String] as? NSNumber else {
                    throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "could not identify the window for a composited screenshot"])
                }
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", number.stringValue, path]
                capture.standardOutput = FileHandle.nullDevice
                capture.standardError = FileHandle.nullDevice
                try capture.run()
                let deadline = Date().addingTimeInterval(5)
                while capture.isRunning && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
                if capture.isRunning { capture.terminate() }
                guard !capture.isRunning, capture.terminationStatus == 0, FileManager.default.fileExists(atPath: path) else {
                    throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "window screenshot failed; verify Screen Recording permission and desktop access"])
                }
                printReply(Reply(ok: true, error: nil, matches: nil, value: path))
                continue
            }
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.verdi.app.uiTourCapture.v2"),
                object: nil,
                userInfo: ["path": path, "pid": String(app.processIdentifier), "title": title],
                deliverImmediately: true
            )
            let deadline = Date().addingTimeInterval(5)
            while !FileManager.default.fileExists(atPath: path) && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            guard FileManager.default.fileExists(atPath: path) else {
                throw NSError(domain: "AXDriver", code: 10, userInfo: [NSLocalizedDescriptionKey: "app did not produce its debug screenshot"])
            }
            printReply(Reply(ok: true, error: nil, matches: nil, value: path))
        default: throw NSError(domain: "AXDriver", code: 64, userInfo: [NSLocalizedDescriptionKey: "unknown op \(request.op)"])
        }
    } catch { printReply(Reply(ok: false, error: error.localizedDescription, matches: tree(), value: nil)) }
}
if ownsApp { app.terminate() }
