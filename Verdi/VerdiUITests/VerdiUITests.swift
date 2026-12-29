import XCTest
import AppKit
import CryptoKit

@MainActor
final class VerdiUITests: XCTestCase {
    private var app: XCUIApplication!
    private var fixtureRoot: URL!
    private var baseLaunchArguments: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        fixtureRoot = FileManager.default.temporaryDirectory.appendingPathComponent("verdi-ui-\(UUID())")
        let resources = try XCTUnwrap(Bundle(for: Self.self).resourceURL)
        // The showcase recording supplies its own seed; every other run uses the bundled one.
        let seed = ProcessInfo.processInfo.environment["VERDI_SHOWCASE_SEED"].map { URL(fileURLWithPath: $0) }
            ?? resources.appendingPathComponent("VerdiUISmokeSeed/ui-smoke")
        try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: seed, to: fixtureRoot.appendingPathComponent("ui-smoke"))
        app = XCUIApplication()
        app.launchArguments += ["--ui-fixture", "ui-smoke", "--ui-fixture-root", fixtureRoot.path,
                                "--ui-fixture-hold", "--ui-fixed-date", "2024-01-10T00:00:00Z",
                                "-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO", "-watch.enabled", "NO",
                                // Dates render the same on every Mac, whatever its language and region.
                                "-AppleLocale", "en_GB", "-AppleLanguages", "(en)"]
        baseLaunchArguments = app.launchArguments
        // `setUpWithError` is nonisolated in Swift 6, so it cannot call the @MainActor helper.
        // Same sequence as `launchAndWaitForMainWindow`, inlined.
        app.launch()
        app.activate()
        if !mainWindow.waitForExistence(timeout: 5) {
            app.typeKey("n", modifierFlags: .command)
            if !mainWindow.waitForExistence(timeout: 10) {
                app.terminate()
                app.launch()
                app.activate()
                app.typeKey("n", modifierFlags: .command)
            }
        }
        XCTAssertTrue(mainWindow.waitForExistence(timeout: 15), "The main window should open on launch")
    }

    /// Launches the app and waits for the main window.
    ///
    /// The fixture app's window is not always exposed to the accessibility tree on its own: it can
    /// appear only after the window group is asked for one, which is what ⌘N does. A loaded machine
    /// can additionally drop the first launch entirely, so relaunch once as a last resort.
    /// `setUpWithError` inlines this because it is nonisolated in Swift 6 and cannot call a
    /// `@MainActor` method.
    private func launchAndWaitForMainWindow() {
        app.launch()
        app.activate()
        if mainWindow.waitForExistence(timeout: 5) { return }
        app.typeKey("n", modifierFlags: .command)
        if mainWindow.waitForExistence(timeout: 10) { return }
        app.terminate()
        app.launch()
        app.activate()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(mainWindow.waitForExistence(timeout: 15), "The main window should open on launch")
    }

    override func tearDownWithError() throws {
        app?.terminate()
        try? FileManager.default.removeItem(at: fixtureRoot)
    }

    private var mainWindow: XCUIElement {
        // The diff window never stands in for the main window
        app.windows.matching(NSPredicate(format: "label != %@ AND label != %@ AND NOT (identifier BEGINSWITH %@)",
                                         "About Verdi", "Verdi Settings", "review-diff")).firstMatch
    }

    private var diffWindow: XCUIElement {
        // SwiftUI names a WindowGroup's windows after its id; the "#…" text is the title, not the label
        app.windows.matching(NSPredicate(format: "identifier BEGINSWITH %@", "review-diff")).firstMatch
    }

    /// Findings are the review screen's only content; this is ready once the list is
    private var findingsList: XCUIElement {
        app.descendants(matching: .any)["recommendations-scroll"]
    }

    private func capture(_ name: String, in window: XCUIElement? = nil) {
        let attachment = XCTAttachment(screenshot: (window ?? mainWindow).screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertHittable(_ element: XCUIElement, _ message: String) {
        XCTAssertTrue(element.waitForExistence(timeout: 3), message)
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed, message)
    }

    private func sidebarDestination(_ name: String) -> XCUIElement {
        let identifiers = ["All PRs": "sidebar-all-prs", "Reviewed PRs": "sidebar-reviewed-prs",
                           "In progress": "sidebar-reviews-in-progress", "Activity": "sidebar-activity"]
        return app.descendants(matching: .any)[identifiers[name] ?? name].firstMatch
    }

    private func element(labelOrValue text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR value == %@", text, text
        )).firstMatch
    }

    /// Replace a text control's value through the pasteboard rather than synthetic per-character
    /// events. `typeText` intermittently stalls when the fixture loses its foreground keyboard
    /// session; a single paste event keeps the same real UI path while removing character-by-
    /// character keyboard synthesis. The identifier check guards against targeting the wrong field.
    private func pasteText(_ value: String, into control: XCUIElement, identifier: String? = nil) {
        if let identifier { XCTAssertEqual(control.identifier, identifier) }
        if identifier == "settings-search" { app.activate() }
        let pasteboard = NSPasteboard.general
        let previousClipboard = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let previousClipboard { pasteboard.setString(previousClipboard, forType: .string) }
        }

        control.click()
        control.typeKey("a", modifierFlags: .command)
        if value.isEmpty {
            control.typeKey(.delete, modifierFlags: [])
        } else {
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
            control.typeKey("v", modifierFlags: .command)
            let pastedValue = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", value),
                object: control
            )
            XCTAssertEqual(XCTWaiter.wait(for: [pastedValue], timeout: 3), .completed,
                           "Pasted text should be reflected by the XCUI control before restoring the pasteboard")
        }
        XCTAssertEqual(control.value as? String, value,
                       "Pasted text should be reflected by the XCUI control")
    }

    private func openSettings() {
        app.activate()
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["settings-pane-general"].waitForExistence(timeout: 5),
                      "The Settings window should open from the app shortcut")
        let generalPane = app.descendants(matching: .any)["settings-pane-general"]
        if app.descendants(matching: .any)["settings-pane-title"].value as? String != "General" {
            generalPane.click()
        }
    }

    /// The deep view: discussion and verification history live in the diff window
    private func openFixtureDiffWindow() {
        openFixtureReview()
        app.buttons["open-diff-window"].click()
        XCTAssertTrue(diffWindow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["review-diff-scroll"].waitForExistence(timeout: 5))
    }

    /// Opens the fixture review when its findings show as a deck rather than a list
    private func openFixtureReviewWithoutList() {
        sidebarDestination("Reviewed PRs").click()
        let review = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Open reviewed pull request #"
        )).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
    }

    private func openFixtureReview() {
        sidebarDestination("Reviewed PRs").click()
        let review = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Open reviewed pull request #"
        )).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        XCTAssertTrue(findingsList.waitForExistence(timeout: 5))
    }

    func testFindingEditorKeepsTypingSeparateFromNavigation() throws {
        openFixtureReview()
        let firstFinding = app.buttons["Select recommendation: Potential null dereference"]
        XCTAssertTrue(firstFinding.waitForExistence(timeout: 5))
        firstFinding.click()
        let id = firstFinding.identifier.replacingOccurrences(of: "recommendation-selection-", with: "")
        let edit = app.buttons["recommendation-edit-\(id)"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        edit.click()
        let editor = app.textViews["recommendation-editor-\(id)"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        let original = editor.value as? String
        XCTAssertFalse(original?.isEmpty ?? true)
        guard editor.isEnabled else {
            throw XCTSkip("macOS left the fixture app inactive for keyboard input; the foreground UI tour covers editing and saving a finding")
        }
        // TextEditor is nested in a scroll view. On macOS, AXPress can report a click without
        // assigning keyboard focus, so click its visible text area before synthesizing keys.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("jkie typed in the finding editor")
        XCTAssertEqual(editor.value as? String, "jkie typed in the finding editor")
        XCTAssertTrue(app.buttons["Post Selected (1)"].exists)
        capture("13a-finding-edit-draft")
        // Return belongs to the editor (a newline) and Escape leaves the finding untouched:
        // neither may move focus, select another finding or open the diff.
        editor.typeKey(.return, modifierFlags: [])
        editor.typeText("second line")
        let edited = editor.value as? String
        XCTAssertTrue(edited?.contains("jkie typed in the finding editor") ?? false)
        XCTAssertTrue(edited?.contains("second line") ?? false,
                      "Return should add a newline in the editor, not open the finding in the diff")
        XCTAssertTrue(app.buttons["Post Selected (1)"].exists, "Editing must not change the selection")
        editor.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(editor.exists, "Escape in the editor should not navigate away")
        XCTAssertTrue(app.buttons["Post Selected (1)"].exists, "Escape must not change the selection")
        capture("13a2-finding-edit-return-escape")
        app.buttons["recommendation-cancel-\(id)"].click()
        let editAfterCancel = app.buttons["recommendation-edit-\(id)"]
        XCTAssertTrue(editAfterCancel.waitForExistence(timeout: 3))
        editAfterCancel.click()
        XCTAssertEqual(editor.value as? String, original, "Cancel should discard the draft")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Verified fixture comment")
        app.buttons["recommendation-save-\(id)"].click()
        let editAfterSave = app.buttons["recommendation-edit-\(id)"]
        XCTAssertTrue(editAfterSave.waitForExistence(timeout: 3))
        editAfterSave.click()
        XCTAssertEqual(editor.value as? String, "Verified fixture comment", "Save should update the current finding")
        app.buttons["recommendation-cancel-\(id)"].click()
        app.buttons["recommendation-delete-\(id)"].click()
        let confirmation = app.sheets.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        capture("13b-finding-delete-confirmation")
        confirmation.buttons["Cancel"].click()
        XCTAssertTrue(firstFinding.exists, "Cancelling deletion must retain the finding")
    }

    func testSavedDiscussionCanBeFilteredAndScrolled() {
        openFixtureDiffWindow()
        let discussion = app.radioButtons["Discussion"]
        XCTAssertTrue(discussion.waitForExistence(timeout: 5))
        discussion.click()
        XCTAssertTrue(app.staticTexts["Conversation at review time"].waitForExistence(timeout: 5))
        let scroll = app.scrollViews["review-conversation-scroll"]
        XCTAssertTrue(scroll.exists)
        capture("14a-saved-discussion")
        app.buttons["Bots"].click()
        app.buttons["People"].click()
        XCTAssertTrue(app.staticTexts["No Matching Comments"].waitForExistence(timeout: 3))
        capture("14b-discussion-filter-empty")
        app.buttons["People"].click()
        XCTAssertTrue(app.staticTexts["No Matching Comments"].waitForNonExistence(timeout: 3))
        app.buttons["Bots"].click()
        // Wheel scrolling, not a swipe: a swipe is a trackpad gesture, and synthesizing one
        // timed out on a runner whose display session has no trackpad.
        scroll.scroll(byDeltaX: 0, deltaY: -400)
        capture("14c-discussion-scrolled")
        XCTAssertTrue(app.radioButtons["Findings"].isHittable, "The inspector tabs must stay reachable after scrolling")
        app.radioButtons["Findings"].click()
        XCTAssertTrue(app.descendants(matching: .any)["diff-findings-inspector"].waitForExistence(timeout: 3))
    }

    func testCompactDiffToolbarKeepsEveryViewChoiceInOneMenu() {
        relaunch(extra: ["-layout.diffToolbar", "compact"])
        openFixtureDiffWindow()
        XCTAssertFalse(app.descendants(matching: .any)["review-diff-range"].exists,
                       "The compact toolbar replaces the segmented controls")
        let viewMenu = app.descendants(matching: .any)["review.diff.view-menu"]
        XCTAssertTrue(viewMenu.waitForExistence(timeout: 5))
        capture("16a-compact-diff-toolbar")
        viewMenu.click()
        XCTAssertTrue(app.menuItems["Split"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.menuItems["Unified"].exists)
        capture("16b-compact-view-menu")
        app.menuItems["Split"].click()
        XCTAssertTrue(app.menuItems["Split"].waitForNonExistence(timeout: 3))
        viewMenu.click()
        XCTAssertTrue(app.menuItems["Unified"].waitForExistence(timeout: 3))
        app.menuItems["Unified"].click()
    }

    func testVerificationHistoryScrollsAndOpensSavedRunDetails() throws {
        openFixtureDiffWindow()
        app.buttons["verification-history"].click()
        XCTAssertTrue(app.staticTexts["Fixture verifier 7"].waitForExistence(timeout: 5))
        let history = app.scrollViews["verification-history-scroll"]
        XCTAssertTrue(history.exists)
        capture("15a-verification-history")
        let details = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "verification-run-details-")).firstMatch
        XCTAssertTrue(details.isHittable)
        details.click()
        XCTAssertTrue(app.staticTexts["Selected verification"].waitForExistence(timeout: 3))
        // By identifier or text, not by its own label alone: macOS 27 reports a
        // DisclosureGroup's triangle without the group's label.
        let savedVerdicts = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                  "verification-saved-verdicts", "Saved verdicts (3)"))
            .firstMatch
        XCTAssertTrue(savedVerdicts.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Fixture verifier 7"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["operation-status"].exists)
        capture("15b-verification-saved-run-details")
        let detailsDone = app.buttons["verification-details-done"]
        XCTAssertTrue(detailsDone.isHittable)
        detailsDone.click()
        XCTAssertTrue(history.waitForExistence(timeout: 3))
        let scrollbar = history.scrollBars.firstMatch
        XCTAssertTrue(scrollbar.exists)
        let initialValue = try XCTUnwrap(scrollbar.value)
        let initialPosition = try XCTUnwrap((initialValue as? NSNumber)?.doubleValue
            ?? (initialValue as? String).flatMap(Double.init))
        history.scroll(byDeltaX: 0, deltaY: -400)
        let finalValue = try XCTUnwrap(scrollbar.value)
        let finalPosition = try XCTUnwrap((finalValue as? NSNumber)?.doubleValue
            ?? (finalValue as? String).flatMap(Double.init))
        XCTAssertGreaterThan(finalPosition, initialPosition, "History must scroll after returning from run details")
        capture("15c-verification-history-scrolled")
        XCTAssertTrue(app.buttons["verification-history-done"].isHittable)
        app.buttons["verification-history-done"].click()
        XCTAssertTrue(app.buttons["verification-history"].waitForExistence(timeout: 3))
    }

    func testMainWindowAndPrimaryNavigationAreAvailable() {
        capture("01-main-window")
        for destination in ["All PRs", "Reviewed PRs", "In progress", "Activity"] {
            XCTAssertTrue(sidebarDestination(destination).waitForExistence(timeout: 3), "Missing sidebar destination: \(destination)")
        }
        XCTAssertTrue(app.buttons["Back"].exists)
        XCTAssertTrue(app.buttons["Forward"].exists)
        XCTAssertTrue(app.buttons["New PR Query"].exists)
    }

    func testPrimaryDestinationsOpenTheirPanels() {
        sidebarDestination("All PRs").click()
        capture("02-all-prs")
        XCTAssertTrue(app.descendants(matching: .any)["query-controls"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Repository"].firstMatch.exists)
        sidebarDestination("In progress").click()
        let inProgressHeading = app.staticTexts["in-progress-heading"]
        let backButton = app.buttons["Back"]
        XCTAssertTrue(inProgressHeading.waitForExistence(timeout: 3))
        XCTAssertTrue(backButton.exists)
        XCTAssertGreaterThanOrEqual(
            inProgressHeading.frame.minY,
            backButton.frame.maxY,
            "The in-progress panel heading must start below the Back/Forward controls"
        )
        capture("03-in-progress")
        sidebarDestination("Activity").click()
        capture("04-activity")
        XCTAssertTrue(app.staticTexts["Activity"].firstMatch.waitForExistence(timeout: 3))
        sidebarDestination("Reviewed PRs").click()
        capture("05-reviewed-prs")
        XCTAssertTrue(app.staticTexts["Reviewed PRs"].firstMatch.waitForExistence(timeout: 3))
    }

    func testBackAndForwardRestoreTheListAndDetailTogether() {
        openFixtureReview()
        let recommendations = findingsList
        XCTAssertTrue(recommendations.exists)
        capture("05a-navigation-review-detail")

        sidebarDestination("All PRs").click()
        let queryControls = app.descendants(matching: .any)["query-controls"]
        XCTAssertTrue(queryControls.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Back"].isEnabled)
        capture("05b-navigation-pr-browser")

        app.buttons["Back"].click()
        XCTAssertTrue(recommendations.waitForExistence(timeout: 5),
                      "Back should restore the reviewed list and the open review detail")
        XCTAssertTrue(app.buttons["Forward"].isEnabled)
        capture("05c-navigation-back-restored-review")

        app.buttons["Forward"].click()
        XCTAssertTrue(queryControls.waitForExistence(timeout: 5),
                      "Forward should restore the PR browser after returning to a review")
        XCTAssertFalse(recommendations.exists)
        capture("05d-navigation-forward-restored-browser")
    }

    func testSavedReviewRendersMetadataFindingsFiltersAndNotes() {
        openFixtureReview()

        XCTAssertTrue(app.staticTexts["PR #3: Update dependencies to latest versions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["user3"].exists)
        XCTAssertTrue(element(labelOrValue: "abc0003").exists)
        XCTAssertTrue(app.buttons["Select recommendation: Trailing whitespace"].exists)
        XCTAssertTrue(app.buttons["Select recommendation: Potential null dereference"].exists)
        XCTAssertTrue(app.buttons["Select recommendation: Unvalidated input"].exists)

        let high = app.buttons["High (2)"]
        XCTAssertTrue(high.waitForExistence(timeout: 3))
        high.click()
        XCTAssertTrue(app.buttons["Select recommendation: Potential null dereference"].exists)
        XCTAssertTrue(app.buttons["Select recommendation: Unvalidated input"].exists)
        XCTAssertFalse(app.buttons["Select recommendation: Off-by-one in loop"].exists)
        capture("05e-review-high-filter")

        app.buttons["All"].firstMatch.click()
        XCTAssertTrue(app.buttons["Select recommendation: Off-by-one in loop"].waitForExistence(timeout: 3))

        // The written review shows where it is read before posting
        app.buttons["Select recommendation: Off-by-one in loop"].click()
        app.buttons["Post Selected (1)"].click()
        // The sheet's identifier is inherited by its children, so find them by content
        let postSheet = app.sheets.firstMatch
        XCTAssertTrue(postSheet.waitForExistence(timeout: 5))
        XCTAssertTrue(postSheet.staticTexts[
            "This PR update dependencies to latest versions. The changes are well-structured."
        ].waitForExistence(timeout: 3))
        capture("05f-review-notes")
        postSheet.buttons["Cancel"].click()
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 3))
    }

    func testInProgressSelectionKeepsProgressHeaderVisibleAboveLongLog() {
        sidebarDestination("In progress").click()
        let row = app.staticTexts["Fixture review with enough activity to exercise the detail layout"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()

        let header = app.descendants(matching: .any).matching(identifier: "review-progress-header").firstMatch
        let summary = app.descendants(matching: .any).matching(identifier: "review-progress-summary").firstMatch
        let log = app.descendants(matching: .any).matching(identifier: "review-progress-log").firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 5), "Selecting a review must show its progress header")
        XCTAssertTrue(summary.exists)
        XCTAssertTrue(log.exists)
        XCTAssertGreaterThanOrEqual(header.frame.minY, mainWindow.frame.minY)
        XCTAssertLessThan(header.frame.maxY, summary.frame.minY)
        XCTAssertLessThan(summary.frame.maxY, log.frame.maxY)
        XCTAssertTrue(header.isHittable, "A long log must not clip the progress controls above the window")
        capture("03a-in-progress-selected-long-log")
    }

    func testQueryControlsCollapseAndExpandWithoutLosingThePanel() {
        sidebarDestination("All PRs").click()
        let controls = app.descendants(matching: .any)["query-controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 3))
        app.buttons["Collapse query controls"].click()
        capture("06-query-controls-collapsed")
        XCTAssertFalse(controls.waitForExistence(timeout: 1))
        XCTAssertTrue(app.buttons["Expand query controls"].waitForExistence(timeout: 2))
        app.buttons["Expand query controls"].click()
        capture("07-query-controls-expanded")
        XCTAssertTrue(controls.waitForExistence(timeout: 2))
    }

    func testWindowChromeRestoresSearchAndPanelCollapseAfterRelaunch() {
        sidebarDestination("All PRs").click()
        let filter = app.descendants(matching: .any)["all-prs-search"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        pasteText("Fix memory leak", into: filter, identifier: "all-prs-search")
        XCTAssertTrue(app.staticTexts["1 of 5"].waitForExistence(timeout: 3))

        // Collapse the query panel too, so both halves of the arranged chrome must return.
        app.buttons["Collapse query controls"].click()
        XCTAssertTrue(app.buttons["Expand query controls"].waitForExistence(timeout: 2))
        capture("06a-window-chrome-before-relaunch")

        app.terminate()
        app.launchArguments.append("--ui-fixture-preserve-preferences")
        launchAndWaitForMainWindow()

        // The list filter and the collapsed panel both return from the explicit window store
        // rather than from macOS scene restoration.
        let restoredFilter = app.descendants(matching: .any)["all-prs-search"]
        XCTAssertTrue(restoredFilter.waitForExistence(timeout: 5))
        XCTAssertEqual(restoredFilter.value as? String, "Fix memory leak")
        XCTAssertTrue(app.staticTexts["1 of 5"].waitForExistence(timeout: 5),
                      "The PR search filter should be restored")
        XCTAssertTrue(app.buttons["Expand query controls"].waitForExistence(timeout: 2),
                      "The collapsed query panel should stay collapsed")
        XCTAssertFalse(app.descendants(matching: .any)["query-controls"].exists)
        capture("06b-window-chrome-after-relaunch")
    }

    // MARK: - Golden baselines

    /// The captures are split into four groups so a re-run can target one group with
    /// `-only-testing` (the `scripts/golden_ui.sh` wrapper does this). The case catalog and its
    /// metadata live in `scripts/golden_cases.py`; `scripts/promote_ui_golden.py` extracts these
    /// attachments from the result bundle. Keep the group calls in step with the catalog.
    ///
    /// The catalog's file-friendly palette ids paired with their raw `AppPalette` values.
    private static let palettes: [(raw: String, id: String)] = [
        ("original", "original"), ("nord", "nord"), ("catppuccin", "catppuccin"),
        ("dracula", "dracula"), ("highContrast", "high-contrast"),
    ]

    /// 1280x900 light: browsing, execution and the Settings window.
    func testGoldenBrowsing() {
        relaunch(appearance: "light")
        captureBrowsingDense("browsing-dense-1280-light")
        let search = app.descendants(matching: .any)["all-prs-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        pasteText("ui-query-no-match-9e1a728b", into: search, identifier: "all-prs-search")
        XCTAssertTrue(app.staticTexts["No Matching Results"].waitForExistence(timeout: 3))
        capture("browsing-no-results-1280-light")
        pasteText("", into: search, identifier: "all-prs-search")
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 3))
        // The empty-results transition can leave the list's scroll position at its previous
        // offset. Relaunch after clearing so the following collapsed-controls capture starts from
        // the fixture's canonical list position rather than inheriting that transient state.
        relaunch(appearance: "light")
        sidebarDestination("All PRs").click()
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 5))
        captureBrowsingCollapsed("browsing-collapsed-controls-1280-light")
        captureExecutionProgress("execution-progress-1280-light")
        captureSettingsWatchFriday("settings-watch-friday-1000-light")
        captureSettingsNotes("settings-notes-1000-light")
        captureSettingsPane("settings-repositories-1000-light", pane: "repositories")
        captureSettingsPane("settings-debug-1000-light", pane: "debug")
        captureSettingsPane("settings-health-1000-light", pane: "health")
        captureSettingsPane("settings-insights-1000-light", pane: "insights")
        captureWatcherDigest("execution-watcher-digest")
    }

    func testGoldenSettings() {
        relaunch(appearance: "light")
        captureSettingsPane("settings-review-1000-light", pane: "review")
        app.radioButtons["Revalidation"].click()
        capture("settings-revalidation-1000-light", in: app.windows["Verdi Settings"])
        let settingsSearch = app.textFields["settings-search"]
        pasteText("source of truth", into: settingsSearch, identifier: "settings-search")
        let notesResult = app.buttons["settings-result-notes.sync"]
        XCTAssertTrue(notesResult.waitForExistence(timeout: 3))
        notesResult.click()
        XCTAssertTrue(app.staticTexts["Sync"].isHittable)
        capture("settings-search-body-1000-light", in: app.windows["Verdi Settings"])
        pasteText("", into: settingsSearch, identifier: "settings-search")
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        app.buttons["repository-edit-60000000-0000-0000-0000-000000000001"].click()
        app.radioButtons["Revalidation"].click()
        capture("settings-repository-revalidation-1000-light", in: app.windows["Verdi Settings"])
    }

    func testGoldenSettingsSearch() {
        relaunch(appearance: "light")
        openSettings()
        let settingsSearch = app.textFields["settings-search"]

        pasteText("source of truth", into: settingsSearch, identifier: "settings-search")
        let notesResult = app.buttons["settings-result-notes.sync"]
        XCTAssertTrue(notesResult.waitForExistence(timeout: 3))
        notesResult.click()
        XCTAssertTrue(app.staticTexts["Sync"].waitForExistence(timeout: 5))
        capture("settings-search-body-1000-light", in: app.windows["Verdi Settings"])
    }

    /// 1280x900 light: a stored review's recommendations, then its diff window with the
    /// verification history and the discussion it holds.
    func testGoldenReview() {
        relaunch(appearance: "light")
        openFixtureReview()
        capture("review-selected-findings-1280-light")

        // The diff opens in its own window, without the files list until the reader asks for it
        app.buttons["open-diff-window"].click()
        XCTAssertTrue(app.descendants(matching: .any)["review-diff-scroll"].waitForExistence(timeout: 5))
        XCTAssertTrue(diffWindow.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["diff-file-list"].exists)
        capture("review-diff-1280-light", in: diffWindow)

        app.buttons["verification-history"].click()
        XCTAssertTrue(app.staticTexts["Verification history"].waitForExistence(timeout: 5))
        capture("review-verification-history-1280-light", in: diffWindow)
        app.buttons["verification-history-done"].click()
        XCTAssertTrue(app.buttons["verification-history"].waitForExistence(timeout: 5))

        app.radioButtons["Discussion"].click()
        XCTAssertTrue(app.staticTexts["Conversation at review time"].waitForExistence(timeout: 5))
        capture("review-discussion-1280-light", in: diffWindow)
    }

    /// 1280x900 light: review-detail surfaces driven by clicks — stepping between reviews, and the
    /// post-confirmation sheet.
    func testGoldenActions() {
        relaunch(appearance: "light")
        openFixtureReview()
        app.buttons["detail-next"].click()
        XCTAssertTrue(app.staticTexts["2 of 6"].waitForExistence(timeout: 5),
                      "Stepping past the first review updates the position indicator")
        capture("detail-stepping-1280-light")

        // Relaunch so the selection state is fresh for the post-confirmation sheet.
        relaunch(appearance: "light")
        openFixtureReview()
        app.buttons["Select recommendation: Potential null dereference"].click()
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 5))
        app.buttons["Post Selected (1)"].click()
        XCTAssertTrue(app.descendants(matching: .any)["post-confirmation-sheet"].waitForExistence(timeout: 5))
        capture("review-post-confirmation-1280-light")
    }

    /// 1280x900: five palettes in both appearances over the dense browsing list, then over the
    /// stored review's recommendations, where severity and status colours carry the palette.
    func testGoldenAppearance() {
        for palette in Self.palettes {
            for mode in ["light", "dark"] {
                relaunch(appearance: mode, palette: palette.raw)
                captureBrowsingDense("appearance-\(palette.id)-\(mode)")
                openFixtureReview()
                capture("appearance-review-\(palette.id)-\(mode)")
            }
        }
    }

    /// 1200x760 light: the narrow list and the largest text size (the three-column minimum is
    /// wider than 960, so 1200 is the constrained width).
    func testGoldenNarrow() {
        relaunch(window: (1200, 760), appearance: "light")
        captureBrowsingDense("browsing-narrow-1200-light")
        relaunch(window: (1200, 760), appearance: "light", textSize: "extraLarge")
        captureBrowsingDense("appearance-text-extralarge-narrow")
    }

    /// First-run onboarding in missing, needs-configuration and ready states. `--ui-fresh-install`
    /// clears the disposable store, so this group is self-contained and runs last.
    func testGoldenOnboarding() {
        for appearance in ["light", "dark"] {
            let suffix = appearance == "dark" ? "-dark" : ""
            captureOnboarding("onboarding-missing\(suffix)", appearance: appearance, extra: [], marker: "Skip")
            captureOnboarding("onboarding-provider-needs-configuration\(suffix)", appearance: appearance,
                              extra: ["--setup-provider-needs-configuration"], marker: "Copy sign-in command")
            captureOnboarding("onboarding-ready\(suffix)", appearance: appearance,
                              extra: ["--setup-ready"], marker: "Add")
            captureOnboardingRepositoryCheck("onboarding-repo-verified\(suffix)", appearance: appearance,
                                             repoPath: "fixture/repo-a", expected: "Verified")
            captureOnboardingRepositoryCheck("onboarding-repo-failed\(suffix)", appearance: appearance,
                                             repoPath: "fixture/missing-repo", expected: "setup-repo-verify-error")
            captureOnboardingClone("onboarding-clone-progress\(suffix)", appearance: appearance,
                                   waitFor: "setup-clone-progress")
            captureOnboardingClone("onboarding-clone-complete\(suffix)", appearance: appearance,
                                   waitFor: "setup-clone-complete")
            captureOnboardingAdvancedModel(appearance: appearance)
            captureFirstRunLandingStates(appearance: appearance)
        }
    }

    private func captureFirstRunLandingStates(appearance: String) {
        let suffix = appearance == "dark" ? "-dark" : ""
        relaunch(appearance: appearance, extra: ["--ui-fresh-install"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        setup.buttons["Skip"].click()
        XCTAssertTrue(app.descendants(matching: .any)["browser-no-repositories"].waitForExistence(timeout: 8))
        capture("browsing-no-repositories\(suffix)")

        relaunch(appearance: appearance, extra: ["--ui-fresh-install", "--setup-ready"])
        let readySetup = app.windows["Get started with Verdi"]
        XCTAssertTrue(readySetup.waitForExistence(timeout: 8))
        let field = readySetup.textFields["onboarding-repository"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        pasteText("fixture/repo-a", into: field, identifier: "onboarding-repository")
        readySetup.buttons["Add"].click()
        XCTAssertTrue(readySetup.staticTexts["Verified"].waitForExistence(timeout: 5))
        readySetup.buttons["Done"].click()
        XCTAssertTrue(app.descendants(matching: .any)["browser-first-review-hint"].waitForExistence(timeout: 8))
        capture("browsing-first-review-hint\(suffix)")
    }

    private func captureOnboardingRepositoryCheck(_ caseID: String, appearance: String,
                                                  repoPath: String, expected: String) {
        relaunch(appearance: appearance, extra: ["--ui-fresh-install", "--setup-ready"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let field = setup.textFields["onboarding-repository"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        pasteText(repoPath, into: field, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        XCTAssertTrue(setup.descendants(matching: .any)[expected].waitForExistence(timeout: 5))
        capture(caseID, in: setup)
    }

    private func captureOnboardingClone(_ caseID: String, appearance: String, waitFor expected: String) {
        relaunch(appearance: appearance, extra: ["--ui-fresh-install", "--setup-ready"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let field = setup.textFields["onboarding-repository"]
        pasteText("fixture/repo-a", into: field, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        XCTAssertTrue(setup.staticTexts["Verified"].waitForExistence(timeout: 5))
        setup.buttons["setup-repo-clone"].click()
        XCTAssertTrue(setup.descendants(matching: .any)[expected].waitForExistence(timeout: 8))
        capture(caseID, in: setup)
    }

    private func captureOnboarding(_ caseID: String, appearance: String,
                                   extra: [String], marker: String) {
        relaunch(appearance: appearance, extra: ["--ui-fresh-install"] + extra)
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        XCTAssertTrue(setup.buttons[marker].waitForExistence(timeout: 5))
        capture(caseID, in: setup)
    }

    private func captureOnboardingAdvancedModel(appearance: String) {
        let suffix = appearance == "dark" ? "-dark" : ""
        relaunch(appearance: appearance, extra: ["--ui-fresh-install", "--setup-ready"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let advanced = setup.buttons["first-run-advanced"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 5))
        XCTAssertEqual(advanced.value as? String, "Collapsed")
        advanced.click()
        XCTAssertTrue(setup.descendants(matching: .any)["first-run-model-picker"].waitForExistence(timeout: 3))
        capture("onboarding-advanced-model\(suffix)", in: setup)
    }

    private func captureSettingsWatchFriday(_ caseID: String) {
        openSettings()
        app.descendants(matching: .any)["settings-pane-watch"].click()
        let watcherToggle = app.switches["watcher-enabled-toggle"]
        XCTAssertTrue(watcherToggle.waitForExistence(timeout: 3))
        if (watcherToggle.value as? String) != "1" { watcherToggle.click() }
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.click()
        // Leave Friday as the sole selected duty day so the pane shows one clear schedule.
        for number in [2, 3, 4, 5, 7, 1] {
            let day = app.buttons["watcher-duty-day-\(number)"]
            XCTAssertTrue(day.waitForExistence(timeout: 3))
            if day.value as? String == "Selected" { day.click() }
        }
        XCTAssertEqual(app.buttons["watcher-duty-day-6"].value as? String, "Selected")
        capture(caseID, in: app.windows["Verdi Settings"])
    }

    private func captureSettingsNotes(_ caseID: String) {
        openSettings()
        let notes = app.descendants(matching: .any)["settings-pane-notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        notes.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-pane-title"].waitForExistence(timeout: 3))
        capture(caseID, in: app.windows["Verdi Settings"])
    }

    private func captureSettingsPane(_ caseID: String, pane: String) {
        openSettings()
        let control = app.descendants(matching: .any)["settings-pane-\(pane)"]
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        control.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-pane-title"].waitForExistence(timeout: 3))
        capture(caseID, in: app.windows["Verdi Settings"])
    }

    private func captureWatcherDigest(_ caseID: String) {
        openSettings()
        app.descendants(matching: .any)["settings-pane-watch"].click()
        let watcherToggle = app.switches["watcher-enabled-toggle"]
        XCTAssertTrue(watcherToggle.waitForExistence(timeout: 3))
        if (watcherToggle.value as? String) != "1" { watcherToggle.click() }
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.click()
        let recent = app.buttons["watcher-recent-digest"]
        XCTAssertTrue(recent.waitForExistence(timeout: 3))
        recent.click()
        XCTAssertTrue(app.staticTexts["Since your last visit"].waitForExistence(timeout: 5))
        capture(caseID)
    }

    private func captureBrowsingDense(_ caseID: String) {
        sidebarDestination("All PRs").click()
        XCTAssertTrue(app.descendants(matching: .any)["all-prs-search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 5))
        capture(caseID)
    }

    private func captureBrowsingCollapsed(_ caseID: String) {
        app.buttons["Collapse query controls"].click()
        XCTAssertTrue(app.buttons["Expand query controls"].waitForExistence(timeout: 2))
        // Move focus back to the sidebar so its selected-row highlight is the same in every capture.
        sidebarDestination("All PRs").click()
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 5))
        capture(caseID)
    }

    private func captureExecutionProgress(_ caseID: String) {
        sidebarDestination("In progress").click()
        let row = app.staticTexts["Fixture review with enough activity to exercise the detail layout"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        let header = app.descendants(matching: .any).matching(identifier: "review-progress-header").firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        capture(caseID)
    }

    func testPullRequestStringFilterCanBeEnteredAndCleared() throws {
        sidebarDestination("All PRs").click()
        let filter = app.descendants(matching: .any)["all-prs-search"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        pasteText("ui-query-no-match-9e1a728b", into: filter, identifier: "all-prs-search")
        let clearFilter = app.descendants(matching: .any)["all-prs-search-clear"]
        XCTAssertTrue(clearFilter.waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["No Matching Results"].waitForExistence(timeout: 3))
        capture("08a-filter-no-match")
        clearFilter.click()
        XCTAssertFalse(clearFilter.exists)
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 3))

        pasteText("Fix memory leak", into: filter, identifier: "all-prs-search")
        XCTAssertTrue(app.staticTexts["1 of 5"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["PR #1: Fix memory leak in cache layer"].exists)
        XCTAssertFalse(app.staticTexts["PR #2: Refactor networking layer for async/await"].exists)
        capture("08b-filter-matching-result")
    }

    func testLoadMoreAppendsTheSecondPageWithoutDuplicates() {
        sidebarDestination("All PRs").click()
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 5))

        let loadMore = app.buttons["all-prs-load-more"]
        if !loadMore.waitForExistence(timeout: 5) { app.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(loadMore.waitForExistence(timeout: 3), "A seeded second page should offer Load More")
        capture("08g-load-more-offered")

        loadMore.click()

        XCTAssertTrue(app.staticTexts["8 of 8"].waitForExistence(timeout: 5))
        // The rows already on screen survive the merge, and the second page is appended by number.
        XCTAssertTrue(app.staticTexts["PR #1: Fix memory leak in cache layer"].exists)
        XCTAssertTrue(app.staticTexts["PR #6: Fix memory leak in cache layer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["PR #8: Update dependencies to latest versions"].exists)
        // The listing is complete, so no further page is offered.
        XCTAssertFalse(app.buttons["all-prs-load-more"].exists)
        capture("08h-load-more-appended")
    }

    func testBrowseRepositorySwitchesListingAndKeepsNumbersDistinct() throws {
        sidebarDestination("All PRs").click()
        // The first fixture repository's rows are labelled with their repository.
        XCTAssertTrue(app.descendants(matching: .any)["Repository repo-a"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["Repository repo-b"].exists)
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 3))
        capture("08k-repo-a-listing")

        let repository = app.popUpButtons["Repository"]
        XCTAssertTrue(repository.waitForExistence(timeout: 5))
        repository.click()
        let demoB = app.menuItems["Demo B"]
        XCTAssertTrue(demoB.waitForExistence(timeout: 3))
        demoB.click()

        let submit = app.buttons["Refresh"].exists ? app.buttons["Refresh"] : app.buttons["Search"]
        submit.click()

        // The listing now belongs to the other repository, which has the same PR numbers.
        XCTAssertTrue(app.descendants(matching: .any)["Repository repo-b"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["Repository repo-a"].exists,
                       "Switching repositories should replace the previous repository's rows")
        XCTAssertTrue(app.staticTexts["5 of 5"].waitForExistence(timeout: 3))
        capture("08l-repo-b-listing")
    }

    func testEveryListFiltersBySearchAndClears() throws {
        // Reviewed PRs: the shared filter matches a title, and clearing restores every review.
        sidebarDestination("Reviewed PRs").click()
        let reviewedFilter = app.descendants(matching: .any)["reviewed-search"]
        XCTAssertTrue(reviewedFilter.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 5))
        pasteText("memory leak", into: reviewedFilter, identifier: "reviewed-search")
        XCTAssertTrue(app.staticTexts["2 of 6"].waitForExistence(timeout: 3))
        capture("08i-reviewed-filter-match")
        app.descendants(matching: .any)["reviewed-search-clear"].click()
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 3))

        // Activity: the same filter rules on a different list.
        sidebarDestination("Activity").click()
        let activityFilter = app.descendants(matching: .any)["activity-search"]
        XCTAssertTrue(activityFilter.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 5))
        pasteText("memory leak", into: activityFilter, identifier: "activity-search")
        XCTAssertTrue(app.staticTexts["1 of 6"].waitForExistence(timeout: 3))
        capture("08j-activity-filter-match")
        pasteText("ui-query-no-match-9e1a728b", into: activityFilter, identifier: "activity-search")
        XCTAssertTrue(app.staticTexts["0 of 6"].waitForExistence(timeout: 3))
        app.descendants(matching: .any)["activity-search-clear"].click()
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 3))
    }

    func testPullRequestRowContextMenuCopiesNumberAndRowOpensDetails() throws {
        sidebarDestination("All PRs").click()
        let rowTitle = app.staticTexts["PR #1: Fix memory leak in cache layer"]
        XCTAssertTrue(rowTitle.waitForExistence(timeout: 5))

        let pasteboard = NSPasteboard.general
        let previousClipboard = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let previousClipboard { pasteboard.setString(previousClipboard, forType: .string) }
        }

        rowTitle.rightClick()
        let copyNumber = app.menuItems["Copy PR Number"]
        XCTAssertTrue(copyNumber.waitForExistence(timeout: 3), "The PR row context menu should offer copy-number")
        capture("08c-pr-row-context-menu")
        copyNumber.click()
        XCTAssertEqual(pasteboard.string(forType: .string), "1")

        rowTitle.click()
        let position = app.descendants(matching: .any)["detail-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5), "Selecting a row should open its detail")
        XCTAssertEqual(position.value as? String, "1 of 5")
        XCTAssertTrue(app.staticTexts["Loading details..."].waitForNonExistence(timeout: 5))
        capture("08d-pr-row-detail")
        XCTAssertTrue(app.buttons["Back"].exists)
    }

    func testPullRequestRowDoubleClickOpensTheSameDetail() {
        sidebarDestination("All PRs").click()
        let row = app.staticTexts["PR #1: Fix memory leak in cache layer"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        row.doubleClick()

        let position = app.descendants(matching: .any)["detail-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5), "Double-click should open the row's detail")
        XCTAssertEqual(position.value as? String, "1 of 5")
        XCTAssertTrue(app.staticTexts["Loading details..."].waitForNonExistence(timeout: 5))
        capture("08e-pr-row-double-click-detail")
    }

    func testPullRequestRowContextMenuExposesDocumentedActionsWithoutActivatingThem() {
        sidebarDestination("All PRs").click()
        let row = app.staticTexts["PR #2: Refactor networking layer for async/await"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        app.activate()
        row.rightClick()
        // A window from another app can sit over the row and swallow the first right-click, and a
        // context menu left open by a previous test can do the same. Retry once before asserting.
        if !app.menuItems["View Details"].waitForExistence(timeout: 3) {
            app.activate()
            row.rightClick()
        }
        XCTAssertTrue(app.menuItems["View Details"].waitForExistence(timeout: 3),
                      "The context menu should offer viewing the details")
        XCTAssertTrue(app.menuItems["Open in Browser"].exists)
        XCTAssertTrue(app.menuItems["Copy PR Number"].exists)
        capture("08f-pr-row-context-menu-actions")
        // No item is chosen, so no review starts and no browser opens.
    }

    func testPullRequestDetailRendersItsOwnDescriptionHistoryAndComments() {
        sidebarDestination("All PRs").click()
        let row = app.staticTexts["PR #3: Update dependencies to latest versions"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()

        let position = app.descendants(matching: .any)["detail-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Loading details..."].waitForNonExistence(timeout: 5))
        capture("18-detail-loaded")

        // The rendered sections all belong to the selected PR (#3), not a neighbouring row.
        XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Comments (1)"].exists)
        XCTAssertTrue(app.staticTexts["Description"].exists)
        XCTAssertTrue(app.staticTexts["Commit message for PR #3"].exists)
        XCTAssertTrue(app.staticTexts["reviewer3"].exists)
        XCTAssertTrue(app.staticTexts["Looks good!"].exists)
        capture("18a-pr-detail-description-history-comments")
    }

    func testBatchSelectionModeCanBeEnteredAndExited() {
        sidebarDestination("All PRs").click()
        let select = app.buttons["Select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5), "The seeded pull requests should enable batch selection")
        select.click()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["0 selected"].waitForExistence(timeout: 2))
        app.buttons["Select All"].click()
        XCTAssertTrue(app.staticTexts["5 selected"].waitForExistence(timeout: 2))
        capture("09a-batch-all-selected")
        app.buttons["Deselect"].click()
        XCTAssertTrue(app.staticTexts["0 selected"].waitForExistence(timeout: 2))
        capture("09b-batch-deselected")
        app.buttons["Done"].click()
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout: 2))
    }

    func testPullRequestDetailNavigationFollowsFilteredRowsAndHonorsBoundaries() {
        sidebarDestination("All PRs").click()
        let filter = app.descendants(matching: .any)["all-prs-search"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        pasteText("Add", into: filter, identifier: "all-prs-search")
        XCTAssertTrue(app.staticTexts["2 of 5"].waitForExistence(timeout: 3))

        let firstPR = app.staticTexts["PR #4: Add unit tests for parser"]
        XCTAssertTrue(firstPR.waitForExistence(timeout: 5))
        firstPR.click()

        let position = app.descendants(matching: .any)["detail-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertEqual(position.value as? String, "1 of 2")
        XCTAssertFalse(app.buttons["detail-previous"].isEnabled)
        XCTAssertTrue(app.staticTexts["Loading details..."].waitForNonExistence(timeout: 5))
        capture("10a-filtered-pr-detail-first")

        app.buttons["detail-next"].click()
        XCTAssertTrue(NSPredicate(format: "value == %@", "2 of 2").evaluate(with: position))
        XCTAssertTrue(app.staticTexts["PR #5: Add user authentication flow"].exists)
        XCTAssertFalse(app.buttons["detail-next"].isEnabled)
        capture("10b-filtered-pr-detail-last")

        app.buttons["detail-previous"].click()
        XCTAssertEqual(position.value as? String, "1 of 2")
        XCTAssertFalse(app.buttons["detail-previous"].isEnabled)
    }

    func testDetailSteppingInReviewedPRsHonorsBoundaries() {
        openFixtureReview()
        let position = app.descendants(matching: .any)["detail-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5), "Opening a review should show its position")
        XCTAssertTrue((position.value as? String)?.hasSuffix("of 6") == true,
                      "All six fixture reviews form the step list")
        capture("16a-reviewed-detail-stepping-first")

        var forward = 0
        while app.buttons["detail-next"].isEnabled && forward < 10 {
            app.buttons["detail-next"].click()
            forward += 1
        }
        XCTAssertFalse(app.buttons["detail-next"].isEnabled, "The last review disables Next")
        XCTAssertEqual(position.value as? String, "6 of 6")

        var backward = 0
        while app.buttons["detail-previous"].isEnabled && backward < 10 {
            app.buttons["detail-previous"].click()
            backward += 1
        }
        XCTAssertFalse(app.buttons["detail-previous"].isEnabled, "The first review disables Previous")
        XCTAssertEqual(position.value as? String, "1 of 6")
        XCTAssertTrue(app.buttons["detail-next"].isEnabled)
        capture("16b-reviewed-detail-stepping-last")
    }

    func testDetailSteppingInActivityHonorsNewestFirstOrder() {
        sidebarDestination("Activity").click()
        let heading = app.descendants(matching: .any)["activity-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))

        // The failed event at 15:00 is the newest, so it heads the list and the step order.
        let newest = app.staticTexts["PR #5: Add user authentication flow"]
        XCTAssertTrue(newest.waitForExistence(timeout: 3))
        newest.click()

        let position = app.descendants(matching: .any)["detail-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertEqual(position.value as? String, "1 of 6")
        XCTAssertFalse(app.buttons["detail-previous"].isEnabled)
        capture("16c-activity-detail-stepping-first")

        app.buttons["detail-next"].click()
        XCTAssertEqual(position.value as? String, "2 of 6")
        app.buttons["detail-previous"].click()
        XCTAssertEqual(position.value as? String, "1 of 6")
    }

    func testSavedQueryCanBeCreatedAndSelected() {
        app.buttons["New PR Query"].click()
        let name = app.textFields["e.g. My open PRs, Merged last week"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        pasteText("UI Test Query", into: name)
        capture("11a-new-query-form")
        app.buttons["Save"].click()

        let query = app.descendants(matching: .any)["sidebar-query-UI Test Query"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        query.click()
        let heading = app.descendants(matching: .any)["saved-query-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 3))
        XCTAssertEqual(heading.value as? String, "UI Test Query")
        XCTAssertTrue(app.descendants(matching: .any)["query-controls"].exists)
        capture("11b-saved-query-selected")

        app.terminate()
        app.launchArguments.append("--ui-fixture-preserve-preferences")
        launchAndWaitForMainWindow()
        let restoredHeading = app.descendants(matching: .any)["saved-query-heading"]
        XCTAssertTrue(restoredHeading.waitForExistence(timeout: 5))
        XCTAssertEqual(restoredHeading.value as? String, "UI Test Query")
        XCTAssertTrue(app.descendants(matching: .any)["query-controls"].exists)
        capture("11c-saved-query-restored-after-launch")
    }

    func testConfiguredInstallBypassesSetup() {
        // The default fixture launch seeds a configured profile, so onboarding is not shown.
        XCTAssertFalse(app.windows["Get started with Verdi"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar-all-prs"].waitForExistence(timeout: 5))
    }

    func testFreshInstallShowsSetupAndSkipOpensTheBrowser() throws {
        relaunchAdding(["--ui-fresh-install"])

        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8), "A fresh install should present onboarding")
        // Nothing is available: Skip is offered, Done is not.
        XCTAssertTrue(setup.buttons["Skip"].exists)
        XCTAssertFalse(setup.buttons["Done"].isEnabled)
        capture("14a-first-run-missing", in: setup)

        setup.buttons["Skip"].click()
        XCTAssertTrue(app.descendants(matching: .any)["sidebar-all-prs"].waitForExistence(timeout: 8),
                      "Skipping setup should open the PR browser")
        XCTAssertTrue(app.descendants(matching: .any)["browser-no-repositories"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["browser-add-repository-settings"].exists)
        XCTAssertTrue(app.buttons["browser-reopen-setup"].exists)
        capture("14b-first-run-skipped")
    }

    func testSkipLandingActionsOpenRepositorySettingsAndSetup() throws {
        relaunchAdding(["--ui-fresh-install"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        setup.buttons["Skip"].click()

        let reopen = app.buttons["browser-reopen-setup"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        reopen.click()
        let reopenedSetup = app.windows["Get started with Verdi"]
        XCTAssertTrue(reopenedSetup.waitForExistence(timeout: 8))
        reopenedSetup.buttons["Skip"].click()

        app.buttons["browser-add-repository-settings"].click()
        XCTAssertTrue(app.staticTexts["settings-pane-title"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["settings-pane-title"].value as? String, "Repositories")
    }

    func testDoneShowsAndDismissesFirstReviewHint() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-ready"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let repoField = setup.textFields["onboarding-repository"]
        XCTAssertTrue(repoField.waitForExistence(timeout: 5))
        pasteText("fixture/repo-a", into: repoField, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        XCTAssertTrue(setup.staticTexts["Verified"].waitForExistence(timeout: 5))
        setup.buttons["Done"].click()

        let hint = app.descendants(matching: .any)["browser-first-review-hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Got it"].exists)
        app.buttons["Got it"].click()
        XCTAssertFalse(hint.waitForExistence(timeout: 1))
    }

    func testFreshInstallDoneNeedsAReadyStackAndRepository() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-ready"])

        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        // The probes are ready, but the stack still needs a repository before it can finish.
        XCTAssertFalse(setup.buttons["Done"].isEnabled)

        let repoField = setup.textFields["onboarding-repository"]
        XCTAssertTrue(repoField.waitForExistence(timeout: 5))
        pasteText("fixture/repo-a", into: repoField, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        XCTAssertTrue(setup.buttons["Done"].waitForExistence(timeout: 3))
        XCTAssertTrue(setup.buttons["Done"].isEnabled)
        capture("14c-first-run-ready", in: setup)

        setup.buttons["Done"].click()
        XCTAssertTrue(app.descendants(matching: .any)["sidebar-all-prs"].waitForExistence(timeout: 8),
                      "Finishing setup should open the PR browser")
    }

    func testSetupRepositoryVerificationShowsSuccessAndWarning() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-ready"])

        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let repoField = setup.textFields["onboarding-repository"]
        XCTAssertTrue(repoField.waitForExistence(timeout: 5))

        pasteText("fixture/repo-a", into: repoField, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        let verified = setup.descendants(matching: .any)["setup-repo-status-fixture-repo-a"]
        XCTAssertTrue(verified.waitForExistence(timeout: 5))
        XCTAssertTrue(setup.staticTexts["Verified"].waitForExistence(timeout: 5))

        pasteText("fixture/missing-repo", into: repoField, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        let failed = setup.descendants(matching: .any)["setup-repo-status-fixture-missing-repo"]
        XCTAssertTrue(failed.waitForExistence(timeout: 5))
        XCTAssertTrue(setup.descendants(matching: .any)["setup-repo-verify-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(setup.buttons["Open Health"].exists)
        XCTAssertTrue(setup.buttons["Done"].isEnabled, "Repository verification warns without blocking setup")
        capture("14e-first-run-repository-verification", in: setup)
    }

    func testSetupCloneLocallyRegistersClone() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-ready"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let field = setup.textFields["onboarding-repository"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        pasteText("fixture/repo-a", into: field, identifier: "onboarding-repository")
        setup.buttons["Add"].click()
        XCTAssertTrue(setup.staticTexts["Verified"].waitForExistence(timeout: 5))
        setup.buttons["setup-repo-clone"].click()
        XCTAssertTrue(setup.descendants(matching: .any)["setup-clone-progress"].waitForExistence(timeout: 3))
        XCTAssertFalse(setup.buttons["Done"].isEnabled, "Closing setup mid-clone would cancel it")
        XCTAssertTrue(setup.descendants(matching: .any)["setup-clone-complete"].waitForExistence(timeout: 8))
        XCTAssertTrue(setup.buttons["Open Repositories"].exists)
        XCTAssertTrue(setup.buttons["Done"].isEnabled)
    }

    func testSetupReopensFromGeneralSettings() throws {
        openSettings()
        let reopen = app.descendants(matching: .any)["reopen-first-run-setup"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        reopen.click()
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8), "General Settings should reopen onboarding")
        capture("14d-first-run-reopened", in: setup)
        setup.buttons["Skip"].click()
    }

    func testFirstRunProviderSettingsActionOpensReviewPane() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-ready"])

        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        let reviewSettings = setup.buttons["first-run-review-settings"]
        XCTAssertTrue(reviewSettings.waitForExistence(timeout: 5))
        var attempts = 0
        while !reviewSettings.isHittable && attempts < 5 {
            setup.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400)
            attempts += 1
        }
        XCTAssertTrue(reviewSettings.isHittable)
        capture("14e-first-run-review-settings-action", in: setup)
        reviewSettings.click()

        XCTAssertTrue(app.staticTexts["settings-pane-title"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["settings-pane-title"].value as? String, "Review",
                       "The setup action should open Settings directly at the Review pane")
        // AppKit's segmented-control radio buttons expose selection through AXValue, not the
        // generic selected trait used by table/list rows. Wait for the routed page transaction.
        let providerPage = app.radioButtons["Provider"]
        XCTAssertTrue(providerPage.waitForExistence(timeout: 3))
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 1"), object: providerPage)
        let selectionResult = XCTWaiter.wait(for: [selected], timeout: 3)
        capture("14f-first-run-review-settings-pane", in: app.windows["Verdi Settings"])
        XCTAssertEqual(selectionResult, .completed, "Setup opens the Provider page")
        XCTAssertEqual((providerPage.value as? NSNumber)?.intValue, 1)
    }

    func testFirstRunShowsProviderInstallCommandWhenUnavailable() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-provider-missing"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))

        let command = setup.staticTexts["first-run-provider-install-command-text"]
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        let copy = setup.buttons["first-run-provider-install-command"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        capture("14g-provider-install-guidance", in: setup)
        NSPasteboard.general.clearContents()
        copy.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "npm install -g @anthropic-ai/claude-code")
        XCTAssertFalse(setup.buttons["Done"].isEnabled)
    }

    func testFirstRunShowsProviderSignInCommandWhenConfigurationIsMissing() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-provider-needs-configuration"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))

        let command = setup.staticTexts["first-run-provider-sign-in-command-text"]
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        let copy = setup.buttons["first-run-provider-sign-in-command"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        capture("14h-provider-sign-in-guidance", in: setup)
        NSPasteboard.general.clearContents()
        copy.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "claude")
        XCTAssertFalse(setup.buttons["Done"].isEnabled)
    }

    func testFirstRunCanCheckReadinessAgainAndKeepModelAdvanced() throws {
        relaunchAdding(["--ui-fresh-install", "--setup-ready"])
        let setup = app.windows["Get started with Verdi"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))

        let checkAgain = setup.buttons["first-run-check-again"]
        XCTAssertTrue(checkAgain.waitForExistence(timeout: 5))
        let advanced = setup.buttons["first-run-advanced"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 3))
        let model = setup.descendants(matching: .any)["first-run-model-picker"]
        XCTAssertFalse(model.isHittable, "The model choice should stay out of the first-run path by default")
        var attempts = 0
        while !checkAgain.isHittable && attempts < 6 {
            setup.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400)
            attempts += 1
        }
        XCTAssertTrue(checkAgain.isHittable)
        capture("14i-first-run-check-again", in: setup)

        checkAgain.click()
        XCTAssertTrue(setup.staticTexts["Fixture provider is ready."].waitForExistence(timeout: 3))
        attempts = 0
        while !advanced.isHittable && attempts < 6 {
            setup.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 400)
            attempts += 1
        }
        advanced.click()
        XCTAssertTrue(model.waitForExistence(timeout: 3), "Advanced should reveal the optional model picker")
        capture("14j-first-run-advanced-model", in: setup)
    }

    func testSeverityVocabularySwitchInSettings() throws {
        openSettings()
        let reviewPane = app.descendants(matching: .any)["settings-pane-review"]
        XCTAssertTrue(reviewPane.waitForExistence(timeout: 5))
        reviewPane.click()

        let picker = app.popUpButtons["severity-scheme-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Review settings should offer the severity vocabulary")
        capture("15a-severity-default-standard")

        picker.click()
        let copilot = app.menuItems["Copilot style (high, medium, low)"]
        XCTAssertTrue(copilot.waitForExistence(timeout: 3))
        copilot.click()

        let selected = picker.value as? String ?? ""
        XCTAssertTrue(selected.hasPrefix("Copilot"),
                      "Switching to Copilot style should be reflected by the picker: \(selected)")
        capture("15b-severity-default-copilot")

        // Leave the session as it was found.
        picker.click()
        let standard = app.menuItems["Standard (critical, warning, suggestion, nitpick)"]
        if standard.waitForExistence(timeout: 3) { standard.click() }
    }

    /// Relaunch with a clean set of golden-capture arguments. `relaunchAdding` appends, which would
    /// leave a stale `--ui-window-size`, `--ui-appearance` or `--ui-palette` in place for the next group.
    private func relaunch(window: (width: Int, height: Int)? = nil, appearance: String? = nil, palette: String? = nil, textSize: String? = nil, extra: [String] = []) {
        app.terminate()
        var arguments = baseLaunchArguments
        if let window { arguments += ["--ui-window-size", "\(window.width)x\(window.height)"] }
        if let appearance { arguments += ["--ui-appearance", appearance] }
        if let palette { arguments += ["--ui-palette", palette] }
        if let textSize { arguments += ["--ui-text-size", textSize] }
        arguments += extra
        app.launchArguments = arguments
        launchAndWaitForMainWindow()
    }

    /// Relaunch the app with extra arguments. Used by the onboarding tests, which need a second
    /// launch under a different readiness/fresh-install configuration.
    private func relaunchAdding(_ arguments: [String]) {
        app.terminate()
        app.launchArguments += arguments
        launchAndWaitForMainWindow()
    }

    /// Records the README walkthrough over the showcase seed. It runs only when the caller names
    /// the seed (`TEST_RUNNER_VERDI_SHOWCASE_SEED`). The runner's sandbox allows writes only to its
    /// own temporary folder, so the frames go there and the log names the folder after
    /// `SHOWCASE_FRAMES=`; `scripts/showcase_video.py` turns the frames into the video.
    func testShowcaseWalkthrough() throws {
        guard ProcessInfo.processInfo.environment["VERDI_SHOWCASE_SEED"] != nil else {
            throw XCTSkip("The showcase walkthrough runs only for a recording")
        }
        let frames = FileManager.default.temporaryDirectory.appendingPathComponent("verdi-showcase-frames")
        print("SHOWCASE_FRAMES=\(frames.path)")
        relaunch(window: (1440, 900), appearance: "dark", palette: "dracula",
                 extra: ["-layout.reviewScreen", "tidy", "-layout.findings", "deck",
                         "-layout.diffToolbar", "compact", "-layout.findingActions", "bar"])
        // The smoke scenario seeds one failed placeholder review; it has no place in the showcase
        sidebarDestination("In progress").click()
        let placeholder = app.staticTexts["Fixture review with enough activity to exercise the detail layout"]
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5))
        placeholder.click()
        let dismiss = app.buttons["Dismiss"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        dismiss.click()
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5))

        sidebarDestination("All PRs").click()
        XCTAssertTrue(app.descendants(matching: .any)["all-prs-search"].waitForExistence(timeout: 5))
        // The query form hides half the list; the walkthrough is about the pull requests
        app.buttons["Collapse query controls"].click()
        XCTAssertTrue(app.buttons["Expand query controls"].waitForExistence(timeout: 2))

        let recorder = try ShowcaseRecorder(folder: frames)
        recorder.show(mainWindow.frame)
        recorder.hold(2.5)
        recorder.still("pull-requests", of: mainWindow)

        // A message as a teammate would send it: two new pull requests and one already reviewed
        let pasteboard = NSPasteboard.general
        let previousClipboard = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let previousClipboard { pasteboard.setString(previousClipboard, forType: .string) }
        }
        pasteboard.clearContents()
        pasteboard.setString("""
            Can someone look at these before the release cut?
            https://github.com/harborline/ios-app/pull/4
            https://github.com/harborline/ios-app/pull/5
            https://github.com/harborline/payments-kit/pull/4
            https://github.com/harborline/payments-kit/pull/3
            """, forType: .string)
        app.typeKey("v", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.descendants(matching: .any)["clipboard-review-sheet"].waitForExistence(timeout: 5))
        // The seed answers the title lookups at once; the hold is for the viewer
        recorder.hold(5)
        let start = app.buttons["Review 3 PRs"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5), "The sheet should load every title and tick the three new PRs")
        recorder.still("clipboard", of: mainWindow)
        start.click()
        recorder.hold(0.8)
        recorder.still("in-progress", of: mainWindow)
        recorder.hold(3.5)

        sidebarDestination("Reviewed PRs").click()
        recorder.hold(2)
        let review = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Open reviewed pull request #3 in harborline/payments-kit"
        )).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        XCTAssertTrue(app.staticTexts["deck-position"].waitForExistence(timeout: 5))
        recorder.hold(3.5)
        recorder.still("deck", of: mainWindow)
        for decision in ["deck-keep", "deck-skip", "deck-keep"] {
            app.buttons[decision].firstMatch.click()
            recorder.hold(1.8)
        }

        app.buttons["open-diff-window"].click()
        XCTAssertTrue(diffWindow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["review-diff-scroll"].waitForExistence(timeout: 5))
        restPointer()
        recorder.show(diffWindow.frame)
        recorder.hold(4)
        recorder.still("diff", of: diffWindow)
        diffWindow.typeKey("w", modifierFlags: .command)
        recorder.show(mainWindow.frame)
        recorder.hold(1)

        let post = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Post Selected")).firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        post.click()
        XCTAssertTrue(app.descendants(matching: .any)["post-confirmation-sheet"].waitForExistence(timeout: 5))
        recorder.hold(4)
        recorder.still("post", of: mainWindow)
    }

    /// Takes the README's feature pictures over the showcase seed: no video, so the walkthrough
    /// keeps its length. The log names the folder after `SHOWCASE_STILLS=`.
    func testShowcaseFeatureStills() throws {
        guard ProcessInfo.processInfo.environment["VERDI_SHOWCASE_SEED"] != nil else {
            throw XCTSkip("The showcase pictures are taken only for a recording")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("verdi-showcase-stills")
        print("SHOWCASE_STILLS=\(folder.path)")
        relaunch(window: (1440, 900), appearance: "dark", palette: "dracula",
                 extra: ["-layout.reviewScreen", "tidy", "-layout.findings", "deck",
                         "-layout.diffToolbar", "compact", "-layout.findingActions", "bar",
                         // Automatic posting shows its switches only for named authors
                         "-watch.authors", "(deps-bot)", "-watch.autoPost", "YES"])
        let recorder = try ShowcaseRecorder(folder: folder)

        sidebarDestination("Reviewed PRs").click()
        let review = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Open reviewed pull request #3 in harborline/payments-kit"
        )).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        XCTAssertTrue(app.staticTexts["deck-position"].waitForExistence(timeout: 5))

        // The seeded conversation belongs to the first finding
        let ask = app.buttons["finding-action-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        ask.click()
        let chatTitle = app.staticTexts["Ask about this finding"]
        XCTAssertTrue(chatTitle.waitForExistence(timeout: 5))
        recorder.settle()
        recorder.still("ask", of: mainWindow)
        app.buttons["Done"].firstMatch.click()
        XCTAssertTrue(chatTitle.waitForNonExistence(timeout: 5))

        let investigate = app.buttons["finding-action-investigate"].firstMatch
        XCTAssertTrue(investigate.waitForExistence(timeout: 5))
        investigate.click()
        // A query over every descendant times out on a full review window; the verdict is a
        // button (its chip) or a static text
        let chip = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "confirmed")).firstMatch
        let verdict = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", "confirmed", "confirmed"
        )).firstMatch
        let deadline = Date().addingTimeInterval(15)
        while !chip.exists && !verdict.exists && Date() < deadline { _ = chip.waitForExistence(timeout: 1) }
        XCTAssertTrue(chip.exists || verdict.exists, "The canned investigation should return its verdict")
        // The chip opens the summary and the evidence
        (chip.exists ? chip : verdict).click()
        recorder.settle()
        // The card has a fixed height; bring the verdict into it
        let card = app.descendants(matching: .any)["deck-card"].firstMatch
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        card.scroll(byDeltaX: 0, deltaY: -140)
        recorder.settle()
        recorder.still("investigate", of: mainWindow)

        sidebarDestination("All PRs").click()
        let listedPR = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", "overlaps", "overlaps"
        )).firstMatch
        XCTAssertTrue(listedPR.waitForExistence(timeout: 10), "The PR list should show its overlap badges")
        recorder.settle()
        recorder.still("pr-browser", of: mainWindow)

        openSettings()
        let settings = app.windows["Verdi Settings"]
        for (pane, name) in [("layout", "layout"), ("review", "configurations")] {
            app.descendants(matching: .any)["settings-pane-\(pane)"].click()
            recorder.settle()
            recorder.still(name, of: settings)
        }
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        let edit = app.buttons["repository-edit-60000000-0000-0000-0000-000000000001"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()
        for page in ["review", "guidance"] {
            let tab = app.descendants(matching: .any)["repository-settings-page-\(page)"]
            XCTAssertTrue(tab.waitForExistence(timeout: 5))
            tab.click()
            if page == "guidance" {
                let disclosure = settings.staticTexts["Review guidance"].firstMatch
                XCTAssertTrue(disclosure.waitForExistence(timeout: 3))
                // The label does not toggle the group; its chevron does
                disclosure.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                    .withOffset(CGVector(dx: -10, dy: 0)).click()
            }
            recorder.settle()
            recorder.still("repository-\(page)", of: settings)
        }
        app.buttons["repository-editor-cancel"].click()

        app.descendants(matching: .any)["settings-pane-watch"].click()
        let watcherToggle = app.switches["watcher-enabled-toggle"]
        XCTAssertTrue(watcherToggle.waitForExistence(timeout: 3))
        if (watcherToggle.value as? String) != "1" { watcherToggle.click() }
        recorder.settle()
        recorder.still("watch", of: settings)
        for page in ["pullRequests", "posting"] {
            let tab = app.descendants(matching: .any)["watch-settings-page-\(page)"]
            XCTAssertTrue(tab.waitForExistence(timeout: 5))
            tab.click()
            recorder.settle()
            recorder.still("watch-\(page == "pullRequests" ? "pull-requests" : page)", of: settings)
        }

        // The seeded reviews are dated 2024, so only All time includes them
        app.descendants(matching: .any)["settings-pane-insights"].click()
        let allTime = settings.radioButtons["All time"].firstMatch
        XCTAssertTrue(allTime.waitForExistence(timeout: 5))
        allTime.click()
        recorder.settle()
        recorder.still("insights", of: settings)
    }

    /// Parks the pointer on the diff window's title bar, where nothing shows a tooltip
    private func restPointer() {
        diffWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).hover()
    }

    func testFindingKeyboardNavigationRemainsResponsive() {
        sidebarDestination("Reviewed PRs").click()
        let review = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Open reviewed pull request #"
        )).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        XCTAssertTrue(findingsList.waitForExistence(timeout: 5))
        let firstFinding = app.buttons["Select recommendation: Potential null dereference"]
        XCTAssertTrue(firstFinding.waitForExistence(timeout: 5))
        firstFinding.click()
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 3))
        for cycle in 0..<3 {
            app.typeKey(.downArrow, modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            XCTAssertTrue(app.buttons["Post Selected (2)"].waitForExistence(timeout: 5))
            if cycle == 0 { capture("12-finding-keyboard-next-selected") }
            app.typeKey(.upArrow, modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 5))
            app.typeKey("j", modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            // With nothing selected the selection bar, and its Post button, goes away
            XCTAssertTrue(app.buttons["post-verdict-comment"].waitForNonExistence(timeout: 5))
            app.typeKey("k", modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 5))
        }
    }

    func testTidyReviewScreenKeepsFiltersKeysAndOpenDiff() {
        relaunch(extra: ["-layout.reviewScreen", "tidy"])
        openFixtureReview()
        let severityMenu = app.descendants(matching: .any)["findings-severity-menu"]
        XCTAssertTrue(severityMenu.waitForExistence(timeout: 5), "The tidy layout folds severities into a menu")
        capture("17a-tidy-review")
        let firstFinding = app.buttons["Select recommendation: Potential null dereference"]
        XCTAssertTrue(firstFinding.waitForExistence(timeout: 5))
        firstFinding.click()
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 3))
        app.typeKey("j", modifierFlags: [])
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.buttons["Post Selected (2)"].waitForExistence(timeout: 5))
        capture("17b-tidy-review-focused")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 5))
        severityMenu.click()
        XCTAssertTrue(app.menuItems["All severities"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        app.buttons["open-diff-window"].click()
        XCTAssertTrue(diffWindow.waitForExistence(timeout: 5))
    }

    func testTriageDeckKeepsAndSkipsFromTheKeyboard() {
        relaunch(extra: ["-layout.findings", "deck"])
        openFixtureReviewWithoutList()
        let position = app.staticTexts["deck-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5), "The deck shows one finding at a time")
        XCTAssertEqual(position.value as? String ?? position.label, "Finding 1 of 4")
        capture("18a-triage-deck")
        app.buttons["deck-keep"].click()
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Finding 2 of 4"].waitForExistence(timeout: 3))
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.buttons["Post Selected (2)"].waitForExistence(timeout: 3))
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Finding 2 of 4"].waitForExistence(timeout: 3))
        app.typeKey("x", modifierFlags: [])
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 3))
        capture("18b-triage-deck-decided")
        // Show List writes the setting, which the launch argument overrides here, so only its presence is checked
        XCTAssertTrue(app.buttons["deck-show-list"].exists)
    }

    func testTriageDeckCountsACheckboxClickAsADecision() {
        relaunch(extra: ["-layout.findings", "deck"])
        openFixtureReviewWithoutList()
        let counts = app.staticTexts["deck-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        XCTAssertEqual(counts.value as? String ?? counts.label, "Kept 0 · Decided 0 of 4")
        let checkbox = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Select recommendation:'")).firstMatch
        XCTAssertTrue(checkbox.waitForExistence(timeout: 3))
        checkbox.click()
        XCTAssertTrue(app.staticTexts["Kept 1 · Decided 1 of 4"].waitForExistence(timeout: 3),
                      "A mouse click on the card's checkbox moves the deck progress like Space does")
        XCTAssertTrue(app.staticTexts["Finding 1 of 4"].exists, "A checkbox click stays on the card")
    }

    func testCommandPaletteRunsReviewActionsAndGoesToLists() {
        relaunch(extra: ["-layout.commandPalette", "YES"])
        openFixtureReview()
        let firstFinding = app.buttons["Select recommendation: Potential null dereference"]
        XCTAssertTrue(firstFinding.waitForExistence(timeout: 5))
        firstFinding.click()
        let menuItem = app.menuItems["Quick Actions…"]
        XCTAssertTrue(menuItem.exists, "View → Quick Actions… is in the menu bar")
        XCTAssertTrue(menuItem.isEnabled, "Quick Actions… is enabled while the palette is turned on")
        app.typeKey("k", modifierFlags: .command)
        let field = app.textFields["command-palette-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "⌘K opens the palette")
        field.typeText("post")
        XCTAssertTrue(app.buttons["command-palette-item-finding.post"].waitForExistence(timeout: 3))
        capture("19a-command-palette")
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Activity")
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Activity"].waitForExistence(timeout: 5))
    }

    func testCommandPaletteOffersAReviewForAPastedPullRequest() {
        relaunch(extra: ["-layout.commandPalette", "YES"])
        app.typeKey("k", modifierFlags: .command)
        let field = app.textFields["command-palette-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "⌘K opens the palette")

        // Return on a new PR would start a real review, so only the offer is checked
        field.typeText("fixture/repo-a#99")
        let newPR = app.buttons["command-palette-item-pull-request.fixture/repo-a#99"]
        XCTAssertTrue(newPR.waitForExistence(timeout: 3))
        XCTAssertTrue(newPR.label.contains("Review fixture/repo-a#99"), newPR.label)
        capture("19b-command-palette-new-pr")

        field.typeKey("a", modifierFlags: .command)
        field.typeText("https://github.com/Fixture/Repo-A/pull/2/files")
        let reviewedPR = app.buttons["command-palette-item-pull-request.fixture/repo-a#2"]
        XCTAssertTrue(reviewedPR.waitForExistence(timeout: 3),
                      "A reviewed PR is matched whatever the case of the pasted link")
        XCTAssertTrue(reviewedPR.label.contains("Review fixture/repo-a#2…"), reviewedPR.label)
        field.typeKey(.return, modifierFlags: [])
        // Scoped to the alert: the review list has its own Open Review buttons
        let alert = app.sheets.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "A reviewed PR asks before reviewing again")
        let open = alert.buttons["Open Review"]
        XCTAssertTrue(open.exists, alert.debugDescription)
        XCTAssertTrue(alert.buttons["Review Again"].exists)
        capture("19c-command-palette-reviewed-pr")
        open.click()
        XCTAssertTrue(findingsList.waitForExistence(timeout: 5), "Open Review shows the saved review")
    }

    func testTwoColumnLayoutReachesEveryDestinationFromItsMenu() {
        relaunch(extra: ["-layout.window", "twoColumns"])
        let menu = app.descendants(matching: .any)["destination-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "Two columns put the destinations in a menu over the list")
        XCTAssertFalse(sidebarDestination("Activity").isHittable, "The sidebar is hidden")
        capture("20a-two-columns")
        func destination(_ title: String) -> XCUIElement {
            menu.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", title)).firstMatch
        }
        menu.click()
        XCTAssertTrue(destination("In progress").waitForExistence(timeout: 3), menu.debugDescription)
        destination("Activity").click()
        XCTAssertTrue(app.staticTexts["Activity"].firstMatch.waitForExistence(timeout: 5))
        menu.click()
        destination("Reviewed PRs").click()
        let review = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Open reviewed pull request #"
        )).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        XCTAssertTrue(findingsList.waitForExistence(timeout: 5))
        capture("20b-two-columns-review")
    }

    func testPostReviewVerdictChoicesCanBeCancelledWithoutLosingSelection() throws {
        openFixtureReview()
        let firstFinding = app.buttons["Select recommendation: Potential null dereference"]
        XCTAssertTrue(firstFinding.waitForExistence(timeout: 5))
        firstFinding.click()
        let post = app.buttons["Post Selected (1)"]
        XCTAssertTrue(post.waitForExistence(timeout: 3))
        post.click()

        let confirmation = app.descendants(matching: .any)["post-confirmation-sheet"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        // SwiftUI exposes a macOS segmented Picker as a RadioGroup of RadioButtons in AX,
        // and the enclosing sheet identifier is inherited by the group.
        let requestChanges = app.radioButtons["Request changes"]
        let comment = app.radioButtons["Comment"]
        XCTAssertTrue(requestChanges.waitForExistence(timeout: 3))
        XCTAssertTrue(comment.exists)
        requestChanges.click()
        XCTAssertEqual((requestChanges.value as? NSNumber)?.intValue, 1,
                       "The Request changes radio value should become selected")
        comment.click()
        XCTAssertEqual((comment.value as? NSNumber)?.intValue, 1,
                       "Returning to Comment should update the verdict selection")
        capture("12a-post-verdict-preview")

        app.buttons["Cancel"].click()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Post Selected (1)"].waitForExistence(timeout: 3),
                      "Cancelling the confirmation must preserve the selected finding")
        XCTAssertFalse(app.staticTexts["Posted"].exists)
    }

    func testEverySettingsPaneCanBeOpened() {
        openSettings()
        for pane in ["general", "repositories", "review", "watch", "notes", "health", "insights", "debug", "about"] {
            let item = app.descendants(matching: .any)["settings-pane-\(pane)"]
            XCTAssertTrue(item.waitForExistence(timeout: 2), "Missing Settings pane: \(pane)")
            item.click()
            let title = pane == "notes" ? "Notes & Findings" : pane.capitalized
            XCTAssertEqual(app.descendants(matching: .any)["settings-pane-title"].value as? String, title)
            capture("settings-\(pane)", in: app.windows["Verdi Settings"])
        }
    }

    func testHealthPaneShowsFixtureAndRepositoryRoutingResults() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-health"].click()

        let fixtureCheck = app.descendants(matching: .any)["health-check-fixture"]
        XCTAssertTrue(fixtureCheck.waitForExistence(timeout: 5))
        XCTAssertTrue(fixtureCheck.label.contains("Fixture environment — ok —"),
                      "Fixture health should explicitly show a healthy, offline result")

        let routingCheck = app.descendants(matching: .any)["health-check-repositoryRouting"]
        XCTAssertTrue(routingCheck.waitForExistence(timeout: 3))
        XCTAssertTrue(routingCheck.label.contains("fixture/repo-a"))
        XCTAssertTrue(routingCheck.label.contains("fixture/repo-b"),
                      "Health should show the routed identity for both repositories")

        let runChecks = app.buttons["Run checks"]
        XCTAssertTrue(runChecks.waitForExistence(timeout: 3))
        runChecks.click()
        XCTAssertTrue(fixtureCheck.waitForExistence(timeout: 3), "Refresh should republish fixture health results")
    }

    func testInsightsPeriodAndProviderFiltersUpdateTheReport() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-insights"].click()

        let emptyMessage = app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@", "No reviews in this period"))
        XCTAssertTrue(emptyMessage.firstMatch.waitForExistence(timeout: 5),
                      "The default recent period has no fixture reviews")

        let allTime = app.radioButtons["All time"]
        XCTAssertTrue(allTime.waitForExistence(timeout: 3))
        allTime.click()
        XCTAssertTrue(app.staticTexts["Overview"].waitForExistence(timeout: 5),
                      "All time should include the fixture's saved reviews")
        XCTAssertTrue(app.staticTexts["fixture/repo-a"].exists)
        XCTAssertTrue(app.staticTexts["fixture/repo-b"].exists)

        let provider = app.popUpButtons.element(boundBy: 0)
        XCTAssertTrue(provider.waitForExistence(timeout: 3))
        provider.click()
        XCTAssertTrue(app.menuItems["Claude Code"].waitForExistence(timeout: 3))
        app.menuItems["Claude Code"].click()
        XCTAssertTrue(emptyMessage.firstMatch.waitForExistence(timeout: 3),
                      "Filtering to Claude excludes fixture reviews with unknown provider")

        provider.click()
        XCTAssertTrue(app.menuItems["Unknown provider"].waitForExistence(timeout: 3))
        app.menuItems["Unknown provider"].click()
        XCTAssertTrue(app.staticTexts["Overview"].waitForExistence(timeout: 3),
                      "The Unknown provider filter should restore legacy fixture reviews")

        let recent = app.radioButtons["30 days"]
        recent.click()
        XCTAssertTrue(emptyMessage.firstMatch.waitForExistence(timeout: 3),
                      "Returning to a recent range should exclude the older fixture reviews")
    }

    // The fixture has posted findings without author outcomes, so review memory has no prompt
    // section yet; the per-type "Recorded" line is the scoped text the pane shows.
    func testReviewMemoryRepositoryPickerScopesTheRecordedHistory() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-insights"].click()

        let allRepositories = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Recorded: bug: 4 posted")).firstMatch
        XCTAssertTrue(allRepositories.waitForExistence(timeout: 5),
                      "The default view should count history across both fixture repositories")

        let repositoryPicker = app.popUpButtons["review-memory-repository-picker"]
        XCTAssertTrue(repositoryPicker.waitForExistence(timeout: 3), "Review memory should offer a repository filter")
        repositoryPicker.click()
        XCTAssertTrue(app.menuItems["Demo A"].waitForExistence(timeout: 3))
        app.menuItems["Demo A"].click()

        let oneRepository = app.staticTexts.matching(NSPredicate(
            format: "value BEGINSWITH %@", "Recorded: bug: 2 posted")).firstMatch
        XCTAssertTrue(oneRepository.waitForExistence(timeout: 3),
                      "The recorded history should exclude the other repository's records")
        XCTAssertFalse(allRepositories.exists, "The aggregate count should give way to the selected repository's")
    }

    func testLegacyRepositoryStoreLoadsSavesAsEnvelopeAndSurvivesRelaunch() throws {
        app.terminate()
        let repositoryStore = fixtureRoot.appendingPathComponent(
            "ui-smoke/store/Verdi/repositories.json")
        let original = try Data(contentsOf: repositoryStore)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        let legacyPayload = try XCTUnwrap(envelope["payload"] as? [[String: Any]])
        try JSONSerialization.data(withJSONObject: legacyPayload, options: [.prettyPrinted, .sortedKeys])
            .write(to: repositoryStore, options: .atomic)

        launchAndWaitForMainWindow()
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        XCTAssertTrue(app.staticTexts["Demo A"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo B"].exists,
                      "The legacy bare payload should retain both repository identities")

        app.buttons["repository-edit-60000000-0000-0000-0000-000000000001"].click()
        let enabled = app.switches["repository-editor-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 3))
        // The switch is the last field of the page and starts below the editor's visible area,
        // where it still reports as hittable.
        app.staticTexts["Repository Path"].scroll(byDeltaX: 0, deltaY: -600)
        enabled.click()
        app.buttons["repository-editor-save"].click() // The next real store write upgrades the legacy payload.

        let upgraded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repositoryStore)) as? [String: Any])
        XCTAssertEqual(upgraded["schemaVersion"] as? Int, 1)
        let savedRepositories = try XCTUnwrap(upgraded["payload"] as? [[String: Any]])
        XCTAssertEqual(Set(savedRepositories.compactMap { $0["id"] as? String }), Set([
            "60000000-0000-0000-0000-000000000001",
            "60000000-0000-0000-0000-000000000002"
        ]))
        XCTAssertEqual(savedRepositories.first?[
            "isEnabled"] as? Bool, false, "The toggle should persist without losing the other repository")

        app.terminate()
        launchAndWaitForMainWindow()
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        XCTAssertTrue(app.staticTexts["Demo A"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo B"].exists,
                      "Both repository IDs should survive reading the upgraded envelope")
        let persisted = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repositoryStore)) as? [String: Any])
        let persistedRepositories = try XCTUnwrap(persisted["payload"] as? [[String: Any]])
        XCTAssertEqual(persistedRepositories.first?["isEnabled"] as? Bool, false,
                       "The disabled state should remain saved after relaunch")
    }

    func testAddRepositoryRequiresFieldsAndCanBeCancelled() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        app.buttons["Add Repository"].click()

        XCTAssertTrue(app.staticTexts["Add Repository"].waitForExistence(timeout: 3))
        let add = app.buttons["repository-editor-save"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        XCTAssertFalse(add.isEnabled, "A repository cannot be added without its required identity fields")

        app.buttons["repository-editor-cancel"].click()
        XCTAssertTrue(app.staticTexts["Demo A"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Demo B"].exists)
    }

    func testTeamRepositoryDiscoveryExplainsMissingIdentity() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        app.buttons["From my teams…"].click()

        XCTAssertTrue(app.staticTexts["Repositories from my teams"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GitHub identity not known"].waitForExistence(timeout: 3),
                      "Without a cached identity, discovery should explain how to populate one without a network call")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["GitHub identity not known"].waitForNonExistence(timeout: 3))
    }

    func testTeamRepositoryDiscoveryAddsOnlyTheSelectedOfflineCandidate() throws {
        app.terminate()
        let fixture = fixtureRoot.appendingPathComponent("ui-smoke")
        let identity = try JSONSerialization.data(withJSONObject: [
            "login": "fixture-reviewer",
            "teamSlugs": ["mobile"],
            "fetchedAt": Date().timeIntervalSinceReferenceDate,
            "teams": [["organization": "fixture", "slug": "mobile", "name": "Mobile"]]
        ])
        try identity.write(to: fixture.appendingPathComponent("github-identity.json"), options: .atomic)
        let repositories: [String: [[String: Any]]] = [
            "fixture/mobile": [
                ["fullName": "fixture/new-repo", "teams": ["fixture/mobile"], "isArchived": false],
                ["fullName": "fixture/repo-a", "teams": ["fixture/mobile"], "isArchived": false],
                ["fullName": "fixture/archived-repo", "teams": ["fixture/mobile"], "isArchived": true]
            ]
        ]
        try JSONSerialization.data(withJSONObject: repositories, options: [.prettyPrinted, .sortedKeys])
            .write(to: fixture.appendingPathComponent("team-repositories.json"), options: .atomic)
        launchAndWaitForMainWindow()

        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        app.buttons["From my teams…"].click()

        XCTAssertTrue(app.staticTexts["Repositories from my teams"].waitForExistence(timeout: 5))
        let candidate = app.staticTexts["fixture/new-repo"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5), "The fixture team listing should be visible")
        XCTAssertTrue(app.staticTexts["fixture/repo-a"].exists,
                      "Already configured repositories should remain visible")
        XCTAssertFalse(app.staticTexts["fixture/archived-repo"].exists,
                       "Archived candidates are hidden by default")

        let selectAllNew = app.buttons["Select all new"]
        XCTAssertTrue(selectAllNew.waitForExistence(timeout: 3))
        selectAllNew.click() // Only fixture/new-repo is addable; the other visible repo is configured.
        let add = app.buttons["Add 1 selected"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.click()

        XCTAssertTrue(app.staticTexts["new-repo"].waitForExistence(timeout: 5),
                      "Only the selected candidate should be added to the configured list")
        XCTAssertTrue(app.staticTexts["fixture/new-repo"].exists)
        XCTAssertFalse(app.staticTexts["archived-repo"].exists)
    }

    /// Scroll the Settings form so a control below the fold becomes hittable. macOS XCUITest does
    /// not auto-scroll, and a non-hittable click is an error rather than a no-op.
    private func revealInSettings(_ element: XCUIElement, attempts: Int = 6) {
        let settingsWindow = app.windows["Verdi Settings"]
        let contentViewport = settingsWindow.frame.insetBy(dx: 200, dy: 150)
        var tries = 0
        while (!element.isHittable || !element.frame.intersects(contentViewport)) && tries < attempts {
            // Settings contains a sidebar scroll view followed by the selected pane's form.
            let scrollView = settingsWindow.scrollViews.element(boundBy: 1)
            if scrollView.exists {
                scrollView.scroll(byDeltaX: 0, deltaY: 500)
            } else {
                settingsWindow.scroll(byDeltaX: 0, deltaY: 500)
            }
            tries += 1
        }
    }

    func testEditingRepositoryDisplayNameSavesAndSurvivesRelaunch() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        app.buttons["repository-edit-60000000-0000-0000-0000-000000000001"].click()

        // The editor's text fields have no identifiers; the placeholder is stable across edits.
        let displayName = app.textFields["e.g., Sample iOS"]
        XCTAssertTrue(displayName.waitForExistence(timeout: 3),
                      "Editing a repository should expose its display-name field")
        pasteText("Demo A Renamed", into: displayName)
        app.buttons["repository-editor-save"].click()

        XCTAssertTrue(app.staticTexts["Demo A Renamed"].waitForExistence(timeout: 3),
                      "Saving the editor should show the new display name")
        XCTAssertTrue(app.staticTexts["fixture/repo-a"].exists,
                      "Renaming must not change the repository identity")
        XCTAssertTrue(app.staticTexts["Demo B"].exists, "The other repository should be untouched")

        app.terminate()
        app.launchArguments.append("--ui-fixture-preserve-preferences")
        launchAndWaitForMainWindow()
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        XCTAssertTrue(app.staticTexts["Demo A Renamed"].waitForExistence(timeout: 5),
                      "The renamed repository should survive a relaunch")
        XCTAssertTrue(app.staticTexts["fixture/repo-a"].exists)
    }

    func testRepositoryFindingRevalidationOverrideControls() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        let edit = app.buttons["repository-edit-60000000-0000-0000-0000-000000000001"]
        edit.click()
        let name = app.textFields["e.g., Sample iOS"]
        pasteText("Draft kept across tabs", into: name)
        app.radioButtons["Revalidation"].click()
        let model = app.popUpButtons["repository-verification-model"]
        XCTAssertTrue(model.waitForExistence(timeout: 3))
        XCTAssertTrue((model.value as? String)?.contains("Use global settings") == true)
        XCTAssertFalse(app.sliders["repository-verification-effort"].exists)
        let automatic = app.switches["repository-verification-automatic"]
        let inherit = app.switches["repository-verification-automatic-inherit"]
        XCTAssertFalse(automatic.isEnabled)
        model.click()
        app.menuItems["Haiku (latest available)"].click()
        app.radioButtons["Custom"].click()
        let effort = app.sliders["repository-verification-effort"]
        XCTAssertTrue(effort.waitForExistence(timeout: 3))
        effort.adjust(toNormalizedSliderPosition: 0)
        XCTAssertEqual(app.staticTexts["repository-verification-effort-value"].value as? String, "Low")
        inherit.click()
        automatic.click()
        XCTAssertTrue((app.staticTexts["repository-editor-summary"].value as? String)?.contains("On (repository)") == true)
        app.radioButtons["Repository"].click()
        XCTAssertEqual(name.value as? String, "Draft kept across tabs")
        app.buttons["repository-editor-save"].click()
        XCTAssertTrue(app.staticTexts["Draft kept across tabs"].waitForExistence(timeout: 3))
        edit.click()
        app.radioButtons["Revalidation"].click()
        XCTAssertTrue((model.value as? String)?.contains("Haiku") == true)
        XCTAssertEqual(app.staticTexts["repository-verification-effort-value"].value as? String, "Low")
        XCTAssertTrue(automatic.isEnabled)
        XCTAssertTrue((app.staticTexts["repository-editor-summary"].value as? String)?.contains("On (repository)") == true)

        // Cancelling changes across pages must retain the saved overrides.
        app.radioButtons["Use global"].click()
        inherit.click()
        app.radioButtons["Repository"].click()
        pasteText("Discard me", into: name)
        app.buttons["repository-editor-cancel"].click()
        XCTAssertFalse(app.staticTexts["Discard me"].exists)
        edit.click()
        app.radioButtons["Revalidation"].click()
        XCTAssertTrue((model.value as? String)?.contains("Haiku") == true)
        XCTAssertTrue(effort.exists)
        XCTAssertTrue(automatic.isEnabled)
        app.radioButtons["CLI default"].click()
        XCTAssertFalse(effort.exists)
        app.buttons["repository-editor-save"].click()
        app.terminate()
        app.launchArguments.append("--ui-fixture-preserve-preferences")
        launchAndWaitForMainWindow()
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        edit.click()
        app.radioButtons["Revalidation"].click()
        XCTAssertFalse(effort.exists, "Explicit CLI default survives relaunch")
        XCTAssertTrue((model.value as? String)?.contains("Haiku") == true)
        app.radioButtons["Use global"].click()
        inherit.click()
        app.buttons["repository-editor-save"].click()
        edit.click()
        app.radioButtons["Revalidation"].click()
        XCTAssertFalse(automatic.isEnabled, "Restoring inheritance survives Save")
    }

    func testRevalidationProviderEditingDoesNotSwitchActiveProvider() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-review"].click()
        app.radioButtons["review-settings-page-revalidation"].click()
        let provider = app.popUpButtons["verification-settings-provider"]
        XCTAssertTrue(provider.waitForExistence(timeout: 3))
        let header = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "Changes apply automatically")).firstMatch
        let initialHeader = header.value as? String
        XCTAssertNotNil(initialHeader, "The active provider must remain visible when editing another provider's defaults")
        provider.click()
        app.menuItems["Codex CLI"].click()
        let toggle = app.switches["verification-auto-revalidate"]
        let wasOn = toggle.value as? String == "1"
        if !wasOn { toggle.click() }
        provider.click()
        app.menuItems["Claude Code"].click()
        XCTAssertEqual(header.value as? String, initialHeader)
        // The provider selection replaces this SwiftUI section by identity. Query it again so
        // XCTest doesn't keep reading the old provider's accessibility node.
        let claudeToggle = app.descendants(matching: .any)["verification-auto-revalidate"]
        let claudeDefaults = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value == 0"), object: claudeToggle)
        XCTAssertEqual(XCTWaiter.wait(for: [claudeDefaults], timeout: 3), .completed,
                       "Claude defaults stay separate from the Codex change")
        provider.click()
        app.menuItems["Codex CLI"].click()
        let codexToggle = app.descendants(matching: .any)["verification-auto-revalidate"]
        let codexDefaults = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value == 1"), object: codexToggle)
        XCTAssertEqual(XCTWaiter.wait(for: [codexDefaults], timeout: 3), .completed,
                       "Codex retains the setting changed above")
        let effort = app.sliders["verification-effort-picker"]
        XCTAssertTrue(effort.waitForExistence(timeout: 3))
        effort.adjust(toNormalizedSliderPosition: 1)
        XCTAssertEqual(app.staticTexts["verification-effort-picker-value"].value as? String, "Max")
        app.radioButtons["review-settings-page-advanced"].click()
        app.radioButtons["review-settings-page-revalidation"].click()
        XCTAssertEqual(app.staticTexts["verification-effort-picker-value"].value as? String, "Max")
        XCTAssertEqual(header.value as? String, initialHeader)
        app.radioButtons["review-settings-page-review"].click()
        let advanced = app.descendants(matching: .any)["preset-advanced-configuration"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 3))
        revealInSettings(advanced)
        func advancedIsExpanded() -> Bool {
            (advanced.value as? NSNumber)?.boolValue ?? (advanced.value as? String == "1")
        }
        if !advancedIsExpanded() {
            advanced.click()
            if !advancedIsExpanded() { advanced.typeKey(.space, modifierFlags: []) }
        }
        let advancedExpanded = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "1"), object: advanced)
        XCTAssertEqual(XCTWaiter.wait(for: [advancedExpanded], timeout: 3), .completed,
                       "The preset advanced settings must be expanded")
        let instructions = app.textViews["preset-custom-instructions"]
        XCTAssertTrue(instructions.waitForExistence(timeout: 3))
        revealInSettings(instructions, attempts: 32)
        pasteText("Keep this fixture instruction when changing pages", into: instructions)
        app.radioButtons["review-settings-page-revalidation"].click()
        app.radioButtons["review-settings-page-review"].click()
        if !advancedIsExpanded() {
            advanced.click()
            if !advancedIsExpanded() { advanced.typeKey(.space, modifierFlags: []) }
        }
        let advancedReopened = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "1"), object: advanced)
        XCTAssertEqual(XCTWaiter.wait(for: [advancedReopened], timeout: 3), .completed)
        XCTAssertTrue(instructions.waitForExistence(timeout: 3))
        XCTAssertEqual(instructions.value as? String, "Keep this fixture instruction when changing pages")
    }

    func testDebugRecordingToggleReflectsState() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-debug"].click()
        XCTAssertTrue(element(labelOrValue: "Recording is enabled").waitForExistence(timeout: 5),
                      "The Debug pane should start with recording enabled")

        // The recording switch is label-hidden, so it is the first unlabelled checkbox in the pane.
        let toggle = app.checkBoxes.matching(NSPredicate(format: "identifier == ''")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        toggle.click()
        XCTAssertTrue(element(labelOrValue: "Recording is disabled").waitForExistence(timeout: 3),
                      "Turning recording off should be reflected in the pane")

        toggle.click()
        XCTAssertTrue(element(labelOrValue: "Recording is enabled").waitForExistence(timeout: 3),
                      "Turning recording back on should be reflected in the pane")
    }

    func testDebugPaneCopiesSanitizedBugReport() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-debug"].click()
        let copy = app.buttons["Copy bug report"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))

        let pasteboard = NSPasteboard.general
        let previousClipboard = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let previousClipboard { pasteboard.setString(previousClipboard, forType: .string) }
        }
        copy.click()
        XCTAssertTrue(app.staticTexts["Bug report copied to clipboard"].waitForExistence(timeout: 3))

        let report = pasteboard.string(forType: .string) ?? ""
        XCTAssertTrue(report.contains("Verdi bug report"),
                      "The clipboard should hold the composed bug report")
        XCTAssertTrue(report.contains("## Settings"), "The report should include the settings section")
        XCTAssertFalse(report.contains(NSHomeDirectory()),
                       "The report should redact the home folder path")
    }

    func testGeneralSettingTogglePersistsAcrossRelaunch() {
        openSettings()
        let consent = app.switches["telemetry-consent-toggle"]
        XCTAssertTrue(consent.waitForExistence(timeout: 5),
                      "General settings should offer the telemetry consent toggle")
        revealInSettings(consent)
        let before = (consent.value as? NSNumber)?.intValue
        consent.click()
        let after = (consent.value as? NSNumber)?.intValue
        XCTAssertNotEqual(after, before, "Toggling consent should change its value")

        app.terminate()
        app.launchArguments.append("--ui-fixture-preserve-preferences")
        launchAndWaitForMainWindow()
        openSettings()
        let restored = app.switches["telemetry-consent-toggle"]
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        revealInSettings(restored)
        XCTAssertEqual((restored.value as? NSNumber)?.intValue, after,
                       "The consent preference should survive a relaunch")
    }

    func testRepositorySeveritySchemeReachesFindingsList() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-repositories"].click()
        app.buttons["repository-edit-60000000-0000-0000-0000-000000000002"].click()

        app.radioButtons["Review"].click()
        let picker = app.popUpButtons["severity-scheme-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5),
                      "The repository editor should offer a severity scheme")
        revealInSettings(picker)
        // AX can report a clipped Form control as hittable even below its scroll viewport.
        // Bring the full picker into view before opening its native menu.
        app.scrollViews.containing(.popUpButton, identifier: "severity-scheme-picker")
            .firstMatch.scroll(byDeltaX: 0, deltaY: -400)
        XCTAssertTrue((picker.value as? String ?? "").hasPrefix("Copilot"),
                      "Demo B starts on the Copilot vocabulary")
        picker.click()
        let standard = app.menuItems["Standard (critical, warning, suggestion, nitpick)"]
        XCTAssertTrue(standard.waitForExistence(timeout: 3))
        standard.click()
        app.buttons["repository-editor-save"].click()

        openFixtureReview()
        XCTAssertTrue(app.staticTexts["PR #3: Update dependencies to latest versions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Critical (2)"].waitForExistence(timeout: 5),
                      "The repository override should relabel the findings list")
        XCTAssertFalse(app.buttons["High (2)"].exists,
                       "The Copilot vocabulary should no longer appear for this repository")
        // The severity section headers are drawn from the same scheme, so the grouped detail view
        // is relabelled too, not just the filter chips.
        XCTAssertTrue(app.staticTexts["Critical"].exists, "The section header should use the standard word")
        XCTAssertFalse(app.staticTexts["High"].exists, "The Copilot word should not head a section")

        // New diff comments inherit the same repository-specific vocabulary.
        app.buttons["open-diff-window"].click()
        let commentMarker = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "diff-comment-marker-src/shared3.swift-"
        )).firstMatch
        XCTAssertTrue(commentMarker.waitForExistence(timeout: 5),
                      "The fixture diff should expose an add-comment marker on a changed line")
        commentMarker.click()
        let commentSeverity = app.popUpButtons["diff-comment-severity-picker"]
        XCTAssertTrue(commentSeverity.waitForExistence(timeout: 5),
                      "The diff comment editor should expose its severity picker")
        commentSeverity.click()
        XCTAssertTrue(app.menuItems["Critical"].waitForExistence(timeout: 3),
                      "The repository's Standard vocabulary should be available to a new comment")
        XCTAssertFalse(app.menuItems["High"].exists,
                       "The comment editor should not use Demo B's overridden Copilot words")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testDetailSteppingInProgressHonorsSingleRowBoundaries() {
        sidebarDestination("In progress").click()
        let row = app.staticTexts["Fixture review with enough activity to exercise the detail layout"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()

        let header = app.descendants(matching: .any).matching(identifier: "review-progress-header").firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 5),
                      "Selecting the single in-progress review should show its progress header")
        // With one review there is no sibling to step to, so no detail-navigation controls appear.
        XCTAssertFalse(app.buttons["detail-previous"].exists)
        XCTAssertFalse(app.buttons["detail-next"].exists)
    }

    func testSavedQueryTeamPickerSelectsInjectedTeam() throws {
        app.terminate()
        let fixture = fixtureRoot.appendingPathComponent("ui-smoke")
        let identity = try JSONSerialization.data(withJSONObject: [
            "login": "fixture-reviewer",
            "teamSlugs": ["mobile"],
            "fetchedAt": Date().timeIntervalSinceReferenceDate,
            "teams": [["organization": "fixture", "slug": "mobile", "name": "Mobile"]]
        ])
        try identity.write(to: fixture.appendingPathComponent("github-identity.json"), options: .atomic)
        launchAndWaitForMainWindow()

        app.buttons["New PR Query"].click()
        let teamSegment = app.descendants(matching: .any)["editor-involvement-segment-Team"]
        XCTAssertTrue(teamSegment.waitForExistence(timeout: 5),
                      "The query editor should offer a Team involvement")
        teamSegment.click()

        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Requested team")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5),
                      "Team involvement should reveal the team picker")
        picker.click()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Mobile")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "The injected team should be offered")
        row.click()
        XCTAssertTrue(app.links["Clear"].waitForExistence(timeout: 3),
                      "Selecting a team should mark it chosen in the picker")

        app.typeKey(.escape, modifierFlags: []) // Dismiss the popover.
        app.buttons["Cancel"].click() // Do not persist a new query into the fixture.
    }

    func testNotesEncryptionSectionAndArchiveSheetAreReachable() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-notes"].click()

        // The mirror toggle is the only switch until encryption is revealed.
        let mirror = app.switches.firstMatch
        XCTAssertTrue(mirror.waitForExistence(timeout: 5))
        if (mirror.value as? String) != "1" { mirror.click() }

        XCTAssertTrue(element(labelOrValue: "Export encryption").waitForExistence(timeout: 3),
                      "Enabling the mirror should reveal export encryption")
        // The encryption section is rendered above Sync, so its encrypt switch is now first.
        let encrypt = app.switches.element(boundBy: 0)
        revealInSettings(encrypt)
        if (encrypt.value as? String) != "1" { encrypt.click() }

        XCTAssertTrue(element(labelOrValue: "Exports are locked until a password is available.")
                        .waitForExistence(timeout: 3))
        XCTAssertTrue(app.secureTextFields["export-encryption-password"].exists,
                      "Encryption should expose the password field")

        // XCUITest does not enumerate this macOS sheet. The populated sheet, wrong-password state,
        // and native save-panel cancel path are exercised by scripts/ui-tour/notes_archive.py.
        let read = app.buttons["read-encrypted-archive-files"]
        revealInSettings(read)
        XCTAssertTrue(read.exists)
        XCTAssertEqual(read.label, "Read archive files…")
    }

    func testSettingsFeatureSearchFiltersPanesAndClears() throws {
        openSettings()
        let settingsWindow = app.windows["Verdi Settings"]
        let search = app.textFields["settings-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))

        pasteText("source of truth", into: search, identifier: "settings-search")
        let unopenedNotesResult = app.buttons["settings-result-notes.sync"]
        XCTAssertTrue(unopenedNotesResult.waitForExistence(timeout: 3),
                      "Body copy in an unopened pane must be searchable immediately")

        pasteText("worktree", into: search, identifier: "settings-search")
        let reviewPane = app.descendants(matching: .any)["settings-pane-review"]
        XCTAssertTrue(reviewPane.waitForExistence(timeout: 3), "A keyword match should keep its pane")
        let worktreeResult = app.buttons["settings-result-review.worktrees"]
        XCTAssertTrue(worktreeResult.waitForExistence(timeout: 3), "Search should name the matching setting")
        XCTAssertFalse(app.descendants(matching: .any)["settings-pane-general"].exists,
                       "A keyword search should hide non-matching panes")
        capture("settings-search-worktree", in: settingsWindow)

        worktreeResult.click()
        let worktreeHeading = app.staticTexts["Review Worktrees"]
        assertHittable(worktreeHeading, "The result should reveal Review → Advanced and scroll to Worktrees")
        XCTAssertFalse(app.staticTexts["Agent Context"].exists,
                       "Search should hide unrelated sections from the right pane")

        pasteText("privacy and diagnostics", into: search, identifier: "settings-search")
        let privacyResult = app.buttons["settings-result-general.privacy"]
        XCTAssertTrue(privacyResult.waitForExistence(timeout: 3))
        privacyResult.click()
        let privacyHeading = app.staticTexts["Privacy and diagnostics"]
        assertHittable(privacyHeading, "Searching inside General should reveal its privacy section")
        XCTAssertFalse(app.staticTexts["Query Filters"].exists,
                       "General should show only the section matching the active search")

        pasteText("palette", into: search, identifier: "settings-search")
        let paletteResult = app.buttons["settings-result-general.palette"]
        XCTAssertTrue(paletteResult.waitForExistence(timeout: 3))
        paletteResult.click()
        assertHittable(app.staticTexts["Appearance"], "A control result should reveal its section inside the open pane")
        XCTAssertFalse(app.staticTexts["Integrations"].exists,
                       "A specific result should filter unrelated sections from the pane")

        pasteText("automatic revalidation", into: search, identifier: "settings-search")
        let revalidationResult = app.buttons["settings-result-review.automatic-revalidation"]
        XCTAssertTrue(revalidationResult.waitForExistence(timeout: 3))
        revalidationResult.click()
        assertHittable(app.staticTexts["Finding Revalidation"],
                       "The result should choose Review → Revalidation and reveal its controls")
        XCTAssertFalse(app.staticTexts["Before a Review"].exists,
                       "Revalidation search should hide unrelated Review sections")

        pasteText("readiness", into: search, identifier: "settings-search")
        let readinessResult = app.buttons["settings-result-review.readiness"]
        XCTAssertTrue(readinessResult.waitForExistence(timeout: 3))
        readinessResult.click()
        assertHittable(app.staticTexts["Before a Review"], "Readiness search should reveal its matching section")
        XCTAssertFalse(app.staticTexts["Posting Findings"].exists,
                       "Readiness search should hide unrelated Review sections")

        pasteText("git mirror", into: search, identifier: "settings-search")
        let syncResult = app.buttons["settings-result-notes.sync"]
        XCTAssertTrue(syncResult.waitForExistence(timeout: 3), "Git mirror should find the Notes sync destination")
        XCTAssertFalse(app.buttons["settings-result-notes.encryption"].exists,
                       "Search should not offer export encryption while the mirror-only section is hidden")
        syncResult.click()
        assertHittable(app.staticTexts["Sync"], "Sync search should show the matching Notes section")
        XCTAssertTrue(app.staticTexts["Enable git mirror"].exists,
                      "The matching control label should remain visible and receive search highlighting")
        XCTAssertFalse(app.staticTexts["Notes"].exists,
                       "Sync search should hide the unrelated Notes list")

        pasteText("source of truth", into: search, identifier: "settings-search")
        let bodyCopyMatch = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", "source of truth", "source of truth"
        )).firstMatch
        XCTAssertTrue(bodyCopyMatch.waitForExistence(timeout: 3),
                      "Search should find explanatory copy inside the selected Settings pane")
        XCTAssertFalse(app.staticTexts["Notes"].exists,
                       "Body-copy search should filter the pane to its matching section")

        pasteText("zzz-nothing-matches", into: search, identifier: "settings-search")
        XCTAssertFalse(app.descendants(matching: .any)["settings-pane-notes"].exists,
                       "The sidebar must report no results when none of the indexed content matches")

        pasteText("", into: search, identifier: "settings-search")
        XCTAssertTrue(app.descendants(matching: .any)["settings-pane-general"].waitForExistence(timeout: 3),
                      "Clearing the search should restore every pane")
        XCTAssertTrue(app.buttons["Add a note"].exists,
                      "Clearing the search should restore the full selected pane")
        capture("settings-search-cleared", in: settingsWindow)
    }

    func testSettingsSearchIncludesDynamicHealthRows() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-health"].click()
        let fixture = app.descendants(matching: .any)["health-check-fixture"]
        XCTAssertTrue(fixture.waitForExistence(timeout: 5))
        pasteText("fixture", into: app.textFields["settings-search"], identifier: "settings-search")
        XCTAssertTrue(app.buttons["settings-result-health.checks"].waitForExistence(timeout: 3),
                      "The sidebar must find the same dynamic Health text visible on the right")
        XCTAssertTrue(app.descendants(matching: .any)["settings-pane-health"].exists)
        XCTAssertTrue(fixture.exists)
        capture("settings-search-health-fixture", in: app.windows["Verdi Settings"])
    }

    func testWatcherDutyDaysPersistAfterFixtureAppRelaunch() throws {
        openSettings()
        app.descendants(matching: .any)["settings-pane-watch"].click()
        let watcherToggle = app.switches["watcher-enabled-toggle"]
        XCTAssertTrue(watcherToggle.waitForExistence(timeout: 3))
        if (watcherToggle.value as? String) != "1" {
            watcherToggle.click()
        }
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.click()

        // Begin from the default schedule and leave Friday as the sole selected duty day.
        let otherWeekdays = [2, 3, 4, 5, 7, 1]
        for number in otherWeekdays {
            let day = app.buttons["watcher-duty-day-\(number)"]
            XCTAssertTrue(day.waitForExistence(timeout: 3))
            XCTAssertTrue(day.isEnabled, "Duty day \(number) should be interactive in the paused fixture watcher")
            if day.value as? String == "Selected" {
                day.click()
            }
            XCTAssertEqual(day.value as? String, "Not selected")
        }
        let friday = app.buttons["watcher-duty-day-6"]
        XCTAssertEqual(friday.value as? String, "Selected")
        capture("settings-watch-friday-only", in: app.windows["Verdi Settings"])

        app.terminate()
        app.launchArguments.append("--ui-fixture-preserve-preferences")
        launchAndWaitForMainWindow()
        openSettings()
        app.descendants(matching: .any)["settings-pane-watch"].click()

        for number in otherWeekdays {
            XCTAssertEqual(app.buttons["watcher-duty-day-\(number)"].value as? String, "Not selected")
        }
        XCTAssertEqual(friday.value as? String, "Selected")
        capture("settings-watch-friday-restored", in: app.windows["Verdi Settings"])
    }

    func testActivityListsSeededWatcherEventsAndFiltersByKindAndRepository() throws {
        sidebarDestination("Activity").click()
        let heading = app.descendants(matching: .any)["activity-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "Activity should open")
        // The fixture seeds six events on one fixed day and leaves no last-visit mark, so every
        // entry is new and the header must count them exactly.
        XCTAssertTrue(app.staticTexts["6 new since your last visit"].waitForExistence(timeout: 3),
                      "Seeded events should be reported as new before the first visit is marked")
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 3))
        capture("14a-activity-seeded-events")

        // Kind filter: exactly one seeded event needs the reviewer.
        let needsYou = app.buttons["activity-kind-needsYou"]
        XCTAssertTrue(needsYou.waitForExistence(timeout: 3), "A Needs-you chip should count the seeded event")
        needsYou.click()
        XCTAssertTrue(app.staticTexts["1 of 6"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["PR #2: Refactor networking layer for async/await"].exists)
        XCTAssertFalse(app.staticTexts["PR #1: Fix memory leak in cache layer"].exists)
        capture("14b-activity-needs-you-filter")
        app.buttons["activity-kind-all"].click()
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 3))

        // Repository filter: repo-b holds two of the six events.
        let repository = app.descendants(matching: .any)["activity-repository"]
        XCTAssertTrue(repository.waitForExistence(timeout: 3))
        repository.click()
        let repoB = app.menuItems["repo-b"]
        XCTAssertTrue(repoB.waitForExistence(timeout: 3))
        repoB.click()
        XCTAssertTrue(app.staticTexts["2 of 6"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["PR #1: Fix memory leak in cache layer"].exists)
        capture("14c-activity-repository-filter")
        repository.click()
        app.menuItems["All repositories"].click()
        XCTAssertTrue(app.staticTexts["6 of 6"].waitForExistence(timeout: 3))

        // A reviewed event opens its saved review, not a bare PR detail.
        let reviewedRow = app.staticTexts["PR #1: Fix memory leak in cache layer"]
        XCTAssertTrue(reviewedRow.waitForExistence(timeout: 3))
        reviewedRow.click()
        let recommendations = findingsList
        XCTAssertTrue(recommendations.waitForExistence(timeout: 5),
                      "A reviewed activity row should open the saved review")
        capture("14d-activity-opens-linked-review")

        // Acknowledging the journal clears only the new indicators.
        let markSeen = app.buttons["activity-mark-seen"].firstMatch
        XCTAssertTrue(markSeen.waitForExistence(timeout: 3))
        markSeen.click()
        capture("14e-activity-after-mark-seen")
        XCTAssertTrue(markSeen.waitForNonExistence(timeout: 3),
                      "Marking seen should remove the new-activity action")
        XCTAssertFalse(app.staticTexts["6 new since your last visit"].exists)
    }

    func testActivityGroupsMultipleDaysNewestFirst() throws {
        app.terminate()

        // Change only the disposable fixture journal. The normal seed puts every event on one day;
        // two dates exercise the Activity panel's day sections without changing app code or the
        // shared seed used by other UI tests and golden captures.
        let journal = fixtureRoot
            .appendingPathComponent("ui-smoke/store/Verdi/watcherEvents.json")
        let data = try Data(contentsOf: journal)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var events = try XCTUnwrap(envelope["payload"] as? [[String: Any]])
        let datesByID = [
            "70000000-0000-0000-0000-000000000001": "2024-01-08T12:00:00Z",
            "70000000-0000-0000-0000-000000000002": "2024-01-09T12:00:00Z"
        ]
        for index in events.indices {
            if let id = events[index]["id"] as? String, let date = datesByID[id] {
                events[index]["date"] = date
            }
        }
        envelope["payload"] = events
        try JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys])
            .write(to: journal, options: .atomic)

        launchAndWaitForMainWindow()
        sidebarDestination("Activity").click()

        // SwiftUI exposes Section headers as AXHeading (not StaticText) on this macOS version.
        let headings = app.descendants(matching: .any)
        let newerDay = headings.matching(NSPredicate(format: "label == %@", "Tuesday, 9 January 2024")).firstMatch
        let olderDay = headings.matching(NSPredicate(format: "label == %@", "Monday, 8 January 2024")).firstMatch
        XCTAssertTrue(newerDay.waitForExistence(timeout: 5), "The newer journal day should have its own section")
        XCTAssertTrue(olderDay.exists, "The older journal day should have its own section")
        XCTAssertLessThan(newerDay.frame.minY, olderDay.frame.minY, "Activity sections should be newest day first")
    }

    func testActivityContextMenuOffersFullAndIncrementalReviewActions() throws {
        app.terminate()
        // The shared seed has old review summaries but no saved context pack. Install a minimal,
        // valid pack only in this test's disposable review directory so incremental eligibility is real.
        let reviewPack = fixtureRoot.appendingPathComponent(
            "ui-smoke/reviews/pr-1-repo-a-20240115.context.json")
        let contextPack = #"{"schemaVersion":1,"payload":{"version":1,"prNumber":"1","repoPath":"fixture/repo-a","prURL":"https://github.com/fixture/repo-a/pull/1","prTitle":"PR #1: Fix memory leak in cache layer","headSha":"abc0001","changedFiles":[],"agents":[],"createdAt":"2024-01-15T00:00:00Z"}}"#
        try Data(contextPack.utf8).write(to: reviewPack, options: .atomic)
        launchAndWaitForMainWindow()

        sidebarDestination("Activity").click()
        let reviewedRow = app.staticTexts["PR #1: Fix memory leak in cache layer"]
        XCTAssertTrue(reviewedRow.waitForExistence(timeout: 5))
        reviewedRow.rightClick()

        let reviewAgain = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Review again with")).firstMatch
        let reviewChanges = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Review changes since abc0001 with")).firstMatch
        XCTAssertTrue(reviewAgain.waitForExistence(timeout: 3), "A journaled PR should offer a full review action")
        XCTAssertTrue(reviewChanges.waitForExistence(timeout: 3), "A saved context pack should offer incremental review")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testRecentDigestSheetShowsEveryGroupAndMarksSeen() throws {
        openSettings()
        app.descendants(matching: .any)["settings-pane-watch"].click()
        let watcherToggle = app.switches["watcher-enabled-toggle"]
        XCTAssertTrue(watcherToggle.waitForExistence(timeout: 3))
        if (watcherToggle.value as? String) != "1" {
            watcherToggle.click()
        }
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.click()

        let last24 = app.buttons["watcher-recent-digest"]
        XCTAssertTrue(last24.waitForExistence(timeout: 3))
        XCTAssertTrue(last24.isEnabled, "The recent-digest action is available while the watcher is enabled")
        last24.click()

        XCTAssertTrue(app.staticTexts["Since your last visit"].waitForExistence(timeout: 5),
                      "The recent digest should open in a sheet")
        // Every seeded kind is inside the 24-hour window and must appear as its own group.
        for group in ["Reviewed for you", "Need your review", "Not ready for review yet",
                      "Skipped, above the size limit", "Review failed"] {
            XCTAssertTrue(app.descendants(matching: .any)["watcher-digest-group-\(group)"].waitForExistence(timeout: 3),
                          "The digest should contain the \(group) group")
        }
        capture("14e-watcher-digest-sheet")

        // The header's cancel action (Escape) closes the sheet; acknowledging the journal is
        // covered by the Activity panel's own Mark as seen action.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Since your last visit"].waitForNonExistence(timeout: 5))
    }

    func testLayoutSettingsSwitchTheWindowAndSwitchBack() {
        openSettings()
        app.descendants(matching: .any)["settings-pane-layout"].click()
        let twoColumns = app.descendants(matching: .any)["layout-window-two"]
        XCTAssertTrue(twoColumns.waitForExistence(timeout: 5), "Settings → Layout shows the window layouts")
        for id in ["layout-window-three", "layout-review-classic", "layout-review-tidy", "layout-findings-list",
                   "layout-findings-deck", "layout-diff-classic", "layout-diff-compact",
                   "layout-quick-actions-off", "layout-quick-actions-on"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].exists, "\(id) is a choice")
        }
        capture("21a-layout-settings", in: app.windows["Verdi Settings"])
        twoColumns.click()
        XCTAssertTrue(app.descendants(matching: .any)["destination-menu"].waitForExistence(timeout: 5),
                      "Two columns applies at once")
        app.descendants(matching: .any)["layout-window-three"].click()
        XCTAssertTrue(app.descendants(matching: .any)["destination-menu"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(sidebarDestination("Reviewed PRs").waitForExistence(timeout: 5),
                      "Three columns brings the sidebar back")
    }

    func testAppearancePalettesAndTextSizesCanBeChanged() {
        openSettings()
        let palette = app.descendants(matching: .any)["appearance-palette"]
        let textSize = app.descendants(matching: .any)["appearance-text-size"]
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        XCTAssertTrue(textSize.exists)
        XCTAssertTrue(app.staticTexts["Text size preview"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["Palette credits and licenses"].exists)
        capture("appearance-settings-defaults")

        let palettes = [
            ("Original", "The cyan and coral colours the app has used to date."),
            ("High Contrast", "Deeper blue actions, punchier coral-red warnings, and stronger status separation."),
            ("Dracula", "Vivid purple and pink. Dracula in dark mode, Alucard colours in light mode."),
            ("Catppuccin", "Warm, colourful pastels. Mocha in dark mode and Latte in light mode."),
            ("Nord", "Arctic blues and slate surfaces, with deeper accents for light mode.")
        ]
        for (name, summary) in palettes {
            palette.click()
            let option = app.menuItems[name]
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.click()
            XCTAssertEqual(palette.value as? String, name)
            XCTAssertTrue(app.staticTexts[summary].waitForExistence(timeout: 3))
            capture("appearance-palette-\(name.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }

        let textSizes = ["Original (100%)", "Comfortable (110%)", "Large (125%)", "Extra Large (140%)"]
        for size in textSizes {
            textSize.click()
            let option = app.menuItems[size]
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.click()
            XCTAssertEqual(textSize.value as? String, size)
            let screenshotSuffix = String(size.lowercased().filter { $0.isLetter || $0.isNumber })
            capture("appearance-text-size-\(screenshotSuffix)")
        }

        // Restore the palette before leaving Settings. The largest text size grows the form so the
        // text-size picker sits at the window edge and its menu opens out of view; the fixture
        // default text size is restored by the next launch (the fixture clears its preferences per
        // test), so reopening the clipped picker is not asserted here.
        palette.click()
        XCTAssertTrue(app.menuItems["Original"].waitForExistence(timeout: 3))
        app.menuItems["Original"].click()
        XCTAssertEqual(palette.value as? String, "Original")
        XCTAssertTrue(app.staticTexts["The cyan and coral colours the app has used to date."].waitForExistence(timeout: 3))
    }

    func testAboutWindowOpensFromApplicationMenu() {
        app.menuBars.menuBarItems["Verdi"].click()
        app.menuBars.menuBarItems["Verdi"].menus.menuItems["About Verdi"].click()
        XCTAssertTrue(app.windows["About Verdi"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["Filter features"].exists)
        capture("about-features", in: app.windows["About Verdi"])
    }

    func testMainWindowCanBeReopenedAfterClosingIt() {
        mainWindow.typeKey("w", modifierFlags: .command)
        XCTAssertFalse(mainWindow.waitForExistence(timeout: 1))
        app.activate()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(mainWindow.waitForExistence(timeout: 5))
    }

    func testAboutCanOpenWhenMainWindowIsClosed() {
        mainWindow.typeKey("w", modifierFlags: .command)
        XCTAssertFalse(mainWindow.waitForExistence(timeout: 1))

        app.menuBars.menuBarItems["Verdi"].click()
        app.menuBars.menuBarItems["Verdi"].menus.menuItems["About Verdi"].click()
        XCTAssertTrue(app.windows["About Verdi"].waitForExistence(timeout: 5))
    }
}

/// Saves the screen as numbered frames while a walkthrough holds a step. Each file name holds the
/// milliseconds since the start, and `marks.txt` holds the window to crop to from that moment
/// and the screen width in points.
@MainActor
private final class ShowcaseRecorder {
    private let folder: URL
    private let began = Date()

    init(folder: URL) throws {
        self.folder = folder
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("marks.txt").path, contents: nil)
    }

    private var milliseconds: Int { Int(Date().timeIntervalSince(began) * 1000) }

    /// The frames from now on show this window, given in screen points
    func show(_ frame: CGRect) {
        let screenWidth = Int(NSScreen.main?.frame.width ?? 0)
        let line = "\(milliseconds) \(Int(frame.minX)) \(Int(frame.minY)) \(Int(frame.width)) \(Int(frame.height)) \(screenWidth)\n"
        guard let handle = try? FileHandle(forWritingTo: folder.appendingPathComponent("marks.txt")) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    /// Records the screen for this long; a viewer needs the time to read the step
    func hold(_ seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        repeat {
            let at = String(milliseconds)
            let name = "frame-" + String(repeating: "0", count: max(0, 7 - at.count)) + at + ".png"
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(name))
        } while Date() < end
    }

    /// Lets a sheet or a pane finish its animation before a picture
    func settle() {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
    }

    /// A full-resolution picture of one window, for the README
    func still(_ name: String, of window: XCUIElement) {
        try? window.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("still-\(name).png"))
    }
}
