import Testing
import AppKit
import SwiftUI
@testable import Verdi

/// Search combines destinations, generated UI copy and current dynamic content.
@Suite("Settings Search Tests")
struct SettingsSearchTests {

    @Test("Settings clone inspection leaves MainActor and pre-cancelled requests do no work")
    @MainActor
    func cloneLookupDoesNotBlockUI() async {
        let request = SettingsCloneLookup.Request(repoPath: "fixture/repo", localPath: nil, roots: [])
        let result = await SettingsCloneLookup.inspect(request) { _ in
            #expect(!Thread.isMainThread, "Clone filesystem reads must never run during MainActor rendering")
            return LocalCloneInspection(status: .missing)
        }
        #expect(result.status == .missing)
        let cancelled = Task {
            await SettingsCloneLookup.inspect(request) { _ in
                Issue.record("A pre-cancelled view lookup must not start filesystem work")
                return LocalCloneInspection(status: .missing)
            }
        }
        cancelled.cancel()
        #expect(await cancelled.value == LocalCloneInspection())
    }

    /// Makes the cell's knob rectangle follow a value set in code. Since macOS 27 the cell
    /// moves its knob in the slider's layout pass, so `calcDrawInfo` alone left the rectangle
    /// at the previous value and every stop but one read as misplaced.
    @MainActor
    private static func refreshKnob(of slider: NSSlider) {
        slider.needsLayout = true
        slider.layoutSubtreeIfNeeded()
        slider.cell?.calcDrawInfo(slider.bounds)
    }

    @Test("Effort captions follow native tick centers at narrow and normal widths", arguments: [0.0, 320.0, 660.0], [12.0, 18.0])
    @MainActor
    func effortTickGeometry(_ width: Double, _ fontSize: Double) {
        _ = NSApplication.shared
        let track = SettingsSliderTrackView(frame: NSRect(x: 0, y: 0, width: width, height: 70))
        track.configure(range: 0...4, captions: ["Low", "Medium", "High", "Extra high", "Max"], fontSize: fontSize)
        track.layoutSubtreeIfNeeded()
        track.layout()
        #expect(track.intrinsicContentSize.height.isFinite && track.intrinsicContentSize.height < 80)
        for (index, caption) in track.captionFields.enumerated() {
            if width >= 320 {
                track.slider.doubleValue = Double(index)
                Self.refreshKnob(of: track.slider)
                let knob = (track.slider.cell as? NSSliderCell)!.knobRect(flipped: track.slider.isFlipped)
                // Native cells round to the backing pixel grid; a half-point is one Retina pixel.
                #expect(abs(caption.frame.midX - (track.slider.frame.minX + knob.midX)) <= 0.5)
                #expect(!caption.isHidden)
                #expect(caption.frame.minX >= 0 && caption.frame.maxX <= width)
                #expect(caption.frame.width >= caption.fittingSize.width)
            }
        }
        track.slider.doubleValue = 1
    }

    @Test("Budget slider fills its grouped Form row without an implicit label column")
    @MainActor
    func budgetFormGeometry() throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: Form {
            Section {
                VStack {
                    SettingsIntegerSlider("Extra large (each agent)", value: .constant(12), range: 1...50,
                        showsField: true, identifier: "fixture-budget")
                    SettingsEffortControl(title: "Reasoning effort", value: .constant("medium"), identifier: "fixture-effort")
                }
            }
        }.formStyle(.grouped).frame(width: 640, height: 380))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 380), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        func tracks(_ view: NSView) -> [SettingsSliderTrackView] {
            view.subviews.flatMap { child in (child as? SettingsSliderTrackView).map { [$0] } ?? tracks(child) }
        }
        let track = try #require(tracks(host).first(where: { $0.captionFields.isEmpty }))
        #expect(track.bounds.width > 500)
        #expect(track.slider.numberOfTickMarks == 0, "Budget values should not add fifty tick marks")
        let effort = try #require(tracks(host).first(where: { !$0.captionFields.isEmpty }))
        #expect(effort.bounds.width > 500)
        for (index, caption) in effort.captionFields.enumerated() {
            effort.slider.doubleValue = Double(index)
            Self.refreshKnob(of: effort.slider)
            let knob = try #require((effort.slider.cell as? NSSliderCell)?.knobRect(flipped: effort.slider.isFlipped))
            #expect(abs(caption.frame.midX - (effort.slider.frame.minX + knob.midX)) <= 0.5)
        }
        effort.slider.doubleValue = 1
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let settledFrames = effort.captionFields.map(\.frame)
        // Repeated painting must not cause another layout/paint feedback cycle.
        for _ in 0..<3 {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            #expect(effort.captionFields.map(\.frame) == settledFrames)
        }
        for (index, caption) in effort.captionFields.enumerated() {
            effort.slider.doubleValue = Double(index)
            Self.refreshKnob(of: effort.slider)
            let knob = try #require((effort.slider.cell as? NSSliderCell)?.knobRect(flipped: effort.slider.isFlipped))
            #expect(abs(caption.frame.midX - (effort.slider.frame.minX + knob.midX)) <= 0.5,
                    "Captions must also match the visible thumb stops after AppKit paints the control")
        }
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: "/private/tmp/verdi-settings-budget-layout.png"))
    }

    @Test("Native slider keyboard and accessibility actions advance exactly one level and clamp")
    @MainActor
    func nativeSliderActions() throws {
        _ = NSApplication.shared
        let track = SettingsSliderTrackView(frame: NSRect(x: 0, y: 0, width: 500, height: 60))
        track.configure(range: 0...4, captions: ["Low", "Medium", "High", "Extra high", "Max"], fontSize: 12)
        track.slider.doubleValue = 1
        var values: [Double] = []
        track.onValueChange = { values.append($0) }
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124))
        track.slider.keyDown(with: event)
        #expect(values == [2])
        #expect(track.slider.accessibilityPerformDecrement())
        #expect(values == [2, 1])
        track.slider.doubleValue = 4
        #expect(track.slider.accessibilityPerformIncrement())
        #expect(track.slider.doubleValue == 4)
        track.slider.isEnabled = false
        #expect(!track.slider.accessibilityPerformDecrement())
        #expect(track.slider.doubleValue == 4, "Inherited disabled controls must reject accessibility edits")
    }

    /// Terms that must lead to a pane, and the pane they belong to.
    private static let expectations: [(term: String, pane: SettingsPane)] = [
        ("effort", .review),
        ("revalidation", .review),
        ("verification", .review),
        ("strategy", .review),
        ("models", .review),
        ("opus", .review),
        ("preset", .review),
        ("github account", .repositories),
        ("claude configuration", .review),
        ("clone", .repositories),
        ("token", .general),
        ("palette", .general),
        ("checks", .health),
        ("review ledger", .notes),
        ("posted findings", .notes),
        ("quoted code", .notes),
        ("review documents", .notes),
        ("encryption", .notes),
        ("keychain", .notes),
        ("provider", .insights),
        ("unknown provider", .insights),
    ]

    @Test("Every term someone would type reaches the pane that holds it")
    func termsReachTheirPane() {
        for expectation in Self.expectations {
            #expect(
                expectation.pane.matches(search: expectation.term),
                "\(expectation.term) should find \(expectation.pane.title)"
            )
        }
    }

    @Test("Every pane has keywords, so none is reachable by its title alone")
    func everyPaneHasKeywords() {
        for pane in SettingsPane.allCases {
            #expect(!pane.searchKeywords.isEmpty)
        }
    }

    @Test("A pane is found by its own title")
    func titleMatches() {
        #expect(SettingsPane.notes.title == "Notes & Findings")
        for pane in SettingsPane.allCases {
            #expect(pane.matches(search: pane.title))
        }
    }

    @Test("An empty search keeps every pane, and nonsense keeps none")
    func emptyAndNonsense() {
        for pane in SettingsPane.allCases {
            #expect(pane.matches(search: "   "))
            #expect(pane.matches(search: "ui-tour-no-match-9e1a728b") == false)
        }
    }

    @Test("Search ignores case and surrounding spaces")
    func searchIsForgiving() {
        #expect(SettingsPane.review.matches(search: "  EFFORT "))
    }

    @Test("Search returns named settings below the pane level, with their real destination")
    func deepSearchResults() throws {
        let privacy = try #require(SettingsSearchItem.results(for: "  PRIVACY   and diagnostics  ").first)
        #expect(privacy.title == "Privacy and diagnostics")
        #expect(privacy.pane == .general)
        #expect(privacy.anchor == "general.privacy")

        let worktrees = try #require(SettingsSearchItem.results(for: "worktree").first {
            $0.id == "review.worktrees"
        })
        #expect(worktrees.reviewPage == .advanced)
        #expect(worktrees.location == "Review › Advanced")

        let revalidation = try #require(SettingsSearchItem.results(for: "automatic revalidation").first {
            $0.id == "review.automatic-revalidation"
        })
        #expect(revalidation.reviewPage == .revalidation)
        #expect(SettingsSearchItem.results(for: "sync", in: .notes).contains { $0.id == "notes.sync" })
        #expect(SettingsSearchItem.results(for: "palette", in: .review).isEmpty)
        #expect(SettingsSearchItem.results(for: "palette", in: .general).contains { $0.id == "general.palette" })
    }

    @Test("Search index has stable, unique targets and no empty result for an empty query")
    func searchIndexIntegrity() {
        let items = SettingsSearchItem.all
        #expect(Set(items.map(\.id)).count == items.count)
        #expect(items.allSatisfy { !$0.title.isEmpty && !$0.anchor.isEmpty })
        #expect(SettingsSearchItem.results(for: "  ").isEmpty)
        #expect(SettingsSearchItem.results(for: "ui-tour-no-match-9e1a728b").isEmpty)
        for pane in SettingsPane.allCases {
            #expect(items.contains { $0.pane == pane }, "\(pane.title) must have a nested search result")
        }
    }

    @Test("The selected pane keeps only sections matching the active search")
    func searchScopeFiltersSections() {
        let worktrees = SettingsSearchScope.make(query: "worktree", pane: .review, reviewPage: .advanced)
        #expect(worktrees.isFiltering)
        #expect(worktrees.anchors == ["review.worktrees"])

        let privacy = SettingsSearchScope.make(query: "privacy and diagnostics", pane: .general)
        #expect(privacy.anchors == ["general.privacy"])

        let wrongReviewPage = SettingsSearchScope.make(query: "worktree", pane: .review, reviewPage: .review)
        #expect(wrongReviewPage.anchors.isEmpty)

        let cleared = SettingsSearchScope.make(query: "  ", pane: .review)
        #expect(!cleared.isFiltering)
    }

    @Test("Section body copy is searchable and every query term gets a text range")
    @MainActor
    func bodyCopySearchAndHighlightRanges() {
        let index = SettingsSearchTextIndex()
        index.register("Every review prompt receives this exact text.", id: UUID(), for: "insights.memory")
        let result = SettingsSearchItem.results(for: "exact text", in: .insights,
                                                bodyTextByAnchor: index.bodyTextByAnchor)
        #expect(result.contains { $0.id == "insights.memory" })

        let sentence = "Every review prompt receives this exact text."
        let matches = SettingsSearchableText.matchingRanges(in: sentence, query: "review exact")
        #expect(matches.map { String(sentence[$0]) } == ["review", "exact"])
        let highlighted = SettingsSearchableText.highlightedText(sentence, query: "prompt")
        let promptRange = try! #require(Range(sentence.range(of: "prompt")!, in: highlighted))
        #expect(highlighted[promptRange].backgroundColor != nil)

        let controlLabel = "Enable git mirror"
        let highlightedControl = SettingsSearchableText.highlightedText(controlLabel, query: "git mirror")
        for term in ["git", "mirror"] {
            let range = try! #require(Range(controlLabel.range(of: term)!, in: highlightedControl))
            #expect(highlightedControl[range].backgroundColor != nil)
        }
        #expect(!SettingsSearchItem.all.first { $0.id == "notes.encryption" }!.matches("git mirror"),
                "A hidden conditional section should not match only the words that enable it")
    }

    @Test("Body text is findable before its pane opens, with one result per matching section")
    func unopenedPaneBodySearch() {
        let notes = SettingsSearchItem.results(for: "source of truth", in: .notes)
        #expect(notes.map(\.id) == ["notes.sync"])
        #expect(SettingsSearchItem.results(for: "five most recent rejections", in: .insights)
            .map(\.id) == ["insights.memory"])
        #expect(Set(SettingsSearchCorpus.byAnchor.keys).isSubset(of: Set(SettingsSearchItem.all.map(\.anchor))))
    }

    @Test("Dynamic titles and details share the sidebar index, and changing data removes old text")
    @MainActor
    func dynamicHealthSearch() {
        let index = SettingsSearchTextIndex()
        let id = UUID()
        index.register("Fixture environment\nCLI, Keychain and network checks are disabled in UI fixtures",
                       id: id, for: "health.checks")
        #expect(SettingsSearchItem.results(for: "fixture", bodyTextByAnchor: index.bodyTextByAnchor)
            .contains { $0.id == "health.checks" })
        #expect(SettingsSearchItem.results(for: "health fixture", bodyTextByAnchor: index.bodyTextByAnchor)
            .contains { $0.id == "health.checks" })
        index.register("Connected to GitHub", id: id, for: "health.checks")
        #expect(SettingsSearchItem.results(for: "fixture", in: .health,
                                         bodyTextByAnchor: index.bodyTextByAnchor).isEmpty)
        index.register("", id: id, for: "health.checks")
        #expect(index.textByAnchorAndID["health.checks"]?.isEmpty == true)
    }

    @Test("Native slider captions highlight matches and remove highlighting when search clears")
    @MainActor
    func nativeCaptionSearchHighlight() {
        let track = SettingsSliderTrackView(frame: NSRect(x: 0, y: 0, width: 320, height: 70))
        track.configure(range: 0...1, captions: ["Low", "High"], fontSize: 12, query: "high")
        #expect(track.captionFields[1].attributedStringValue.attribute(.backgroundColor, at: 0,
                                                                     effectiveRange: nil) != nil)
        #expect(track.captionFields[0].attributedStringValue.attribute(.backgroundColor, at: 0,
                                                                     effectiveRange: nil) == nil)
        track.configure(range: 0...1, captions: ["Low", "High"], fontSize: 12)
        #expect(track.captionFields[1].attributedStringValue.attribute(.backgroundColor, at: 0,
                                                                     effectiveRange: nil) == nil)
    }

    @Test("Settings pane requests are consumed once and stale requests cannot replace newer ones")
    @MainActor
    func paneRequestsAreOneShot() {
        let router = SettingsPaneRouter()
        router.request(.repositories)
        let repositoriesRequest = router.pendingRequest!
        router.request(.review)

        #expect(router.consume(repositoriesRequest) == nil)
        let reviewRequest = router.pendingRequest!
        #expect(router.consume(reviewRequest) == .review)
        #expect(router.pendingRequest == nil)
        #expect(router.consume(reviewRequest) == nil)
    }
    @Test("Search selects the setting's page and explicit setup requests preserve the destination")
    @MainActor
    func reviewPageDestinations() {
        #expect(ReviewSettingsPage.matching(search: "  Revalidation ") == .revalidation)
        #expect(ReviewSettingsPage.matching(search: "verification") == .revalidation)
        #expect(ReviewSettingsPage.matching(search: "worktrees") == .advanced)
        #expect(ReviewSettingsPage.matching(search: "Claude configuration") == .provider)
        #expect(ReviewSettingsPage.matching(search: "budget") == .review)
        #expect(ReviewSettingsPage.matching(search: "") == .review)
        let router = SettingsPaneRouter()
        router.request(.review, reviewPage: .provider)
        let request = router.pendingRequest!
        #expect(request.reviewPage == .provider)
        #expect(router.consume(request) == .review)
        #expect(router.consume(request) == nil)
    }

    @Test("Effort controls preserve inheritance and CLI semantics and map every labelled stop")
    func effortControlSemantics() {
        #expect(SettingsEffortSource.resolve(nil) == .inherited)
        #expect(SettingsEffortSource.resolve("") == .cli)
        #expect(SettingsEffortSource.resolve("future-level") == .custom)
        #expect(SettingsEffortScale.index(for: "future-level") == nil)
        for (index, level) in ["low", "medium", "high", "xhigh", "max"].enumerated() {
            #expect(SettingsEffortScale.index(for: level) == index)
            #expect(SettingsEffortScale.value(at: index) == level)
        }
    }

}
