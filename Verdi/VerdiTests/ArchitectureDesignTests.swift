import AppKit
import SwiftUI
import Testing
@testable import Verdi

@Suite("Architecture design")
@MainActor
struct ArchitectureDesignTests {
    @Test("Fallback notices wrap in activity rows, including older saved phase entries",
          arguments: [320.0, 760.0], [ReviewLogEntry.Kind.status, .phase])
    func fallbackNoticeLayout(_ width: Double, _ kind: ReviewLogEntry.Kind) {
        _ = NSApplication.shared
        let notice = "CLI default (gpt-6.1-sol) unavailable; retrying verification with gpt-6-sol. Your model preference is unchanged. The saved reviewed commit and selected findings are retained."
        let host = NSHostingView(rootView: ReviewLogRow(entry: .init(id: 0, kind: kind, area: nil, text: notice))
            .frame(width: width))
        let size = host.fittingSize
        #expect(size.width.isFinite && size.width == width)
        #expect(size.height.isFinite && size.height > (width == 320 ? 45 : 20))
        #expect(size.height < 300)
    }

    @Test("Bundle warning cannot inflate the column minimum height at zero width",
          arguments: [0.0, 400.0, 900.0])
    func bundleWarningMinimumHeight(_ width: Double) {
        _ = NSApplication.shared
        let warning = String(repeating: "Repository and personal instructions are loaded together. ", count: 6)
        let oldLayout = NSHostingView(rootView: VStack {
            AppMessageBanner(message: warning)
            ScrollView { Text("Synthetic finding") }
        }.frame(width: width))
        let newLayout = NSHostingView(rootView: RecommendationScrollBody(warning: warning) {
            Text("Synthetic finding")
        }.frame(width: width))
        let oldHeight = oldLayout.fittingSize.height
        let newHeight = newLayout.fittingSize.height
        print("Bundle warning sizing: width=\(width), outsideScrollHeight=\(oldHeight), insideScrollHeight=\(newHeight)")
        #expect(newHeight.isFinite && newHeight < 650)
        if width == 0 {
            #expect(oldHeight > 650)
            #expect(newHeight < oldHeight)
        }
    }

    @Test("Active review rows fit narrow columns with long titles and activity",
          arguments: [240.0, 320.0, 480.0], [false, true])
    func activeReviewRowLayout(_ width: Double, _ failed: Bool) throws {
        _ = NSApplication.shared
        var progress = ReviewInProgress(id: "fixture", prNumber: "70",
            prTitle: "Improve Swift architecture, review reliability and shared design patterns",
            prURL: URL(string: "https://example.com/70")!,
            repoPath: "fixture/verdi-app", author: "fixture",
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), configuredEffort: "High")
        progress.phase = .runningAgents(total: 2)
        progress.agentOrder = [.bugs, .performance]
        progress.toolCallCount = 17
        progress.lastActivity = "Read Services/AnIntentionallyLongFilenameForLayout.swift"
        progress.error = failed ? "Provider unavailable; retry when access is restored." : nil
        let host = NSHostingView(rootView: ReviewInProgressRow(progress: progress)
            .frame(width: width).fixedSize(horizontal: false, vertical: true))
        let size = host.fittingSize
        #expect(size.width.isFinite && abs(size.width - width) < 1)
        #expect(size.height.isFinite && size.height > 100 && size.height < 400)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: "/private/tmp/verdi-architecture-design")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "active-row-\(Int(width))-\(failed ? "failed" : "running").png"))
    }

    @Test("Bundle control remains available to inspect progress regardless of selection")
    func bundleControlStates() {
        let progress = InvestigationProgress()
        progress.findingTitles = ["First", "Second", "Third"]
        let control = BundleVerificationControl(progress: progress, selectedCount: 0,
            hasOtherVerification: true, isPosting: false, onVerify: {}, onOpenProgress: { _ in })
        #expect(control.isRunning)
        #expect(control.isEnabled)
        progress.isRunning = false
        #expect(!control.isRunning)
        #expect(!control.isEnabled)
        let ready = BundleVerificationControl(progress: nil, selectedCount: 3,
            hasOtherVerification: false, isPosting: false, onVerify: {}, onOpenProgress: { _ in })
        #expect(ready.isEnabled)
        let busy = BundleVerificationControl(progress: nil, selectedCount: 3,
            hasOtherVerification: true, isPosting: false, onVerify: {}, onOpenProgress: { _ in })
        #expect(!busy.isEnabled)
    }

    @Test("Bundle control has finite layout before, during and after verification",
          arguments: [false, true])
    func bundleControlLayout(_ running: Bool) throws {
        _ = NSApplication.shared
        let progress = InvestigationProgress()
        progress.isRunning = running
        progress.findingTitles = Array(repeating: "Synthetic finding", count: 12)
        let host = NSHostingView(rootView: BundleVerificationControl(
            progress: progress, selectedCount: 12, hasOtherVerification: false,
            isPosting: false, onVerify: {}, onOpenProgress: { _ in }))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 44)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width.isFinite && host.fittingSize.width > 0)
        #expect(host.fittingSize.height.isFinite && host.fittingSize.height > 0)
        progress.isRunning.toggle()
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width.isFinite && host.fittingSize.width > 0)
        #expect(host.fittingSize.height.isFinite && host.fittingSize.height > 0)
    }

    @Test("Operation states distinguish progress, success, failure and cancellation")
    func operationStates() {
        #expect(AppOperationState.running("Checking").isRunning)
        #expect(!AppOperationState.completed("Complete").isRunning)
        #expect(AppOperationState.failed("Failed").symbol == "exclamationmark.triangle.fill")
        #expect(AppOperationState.cancelled.label == "Stopped")
        var review = ReviewInProgress(id: "fixture", prNumber: "1", prTitle: "Fixture",
            prURL: URL(string: "https://example.com/1")!, repoPath: "fixture/repo", author: "fixture",
            startedAt: Date(), configuredEffort: "Medium")
        #expect(review.operationState == .running("Reviewing"))
        review.isComplete = true
        #expect(review.operationState == .completed("Complete"))
        review.error = "Failure"
        #expect(review.operationState == .failed("Failed"))
        review.wasStopped = true
        #expect(review.operationState == .cancelled)
        let investigation = InvestigationProgress()
        #expect(investigation.operationState == .running("Starting…"))
        investigation.isRunning = false
        investigation.status = "Verified"
        #expect(investigation.operationState == .completed("Verified"))
        investigation.error = "Provider unavailable"
        #expect(investigation.operationState == .failed("Provider unavailable"))
        investigation.wasStopped = true
        #expect(investigation.operationState == .cancelled)
    }

    @Test("Long sheet content scrolls inside bounded light, dark and increased contrast layouts",
          arguments: ["light", "dark", "increased-contrast"])
    func sheetLayout(_ appearance: String) throws {
        _ = NSApplication.shared
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let content = VStack(spacing: 0) {
            AppSheetHeader(title: "Verification history", subtitle: "Synthetic layout fixture") {
                Button("Done") {}
            }
            Divider()
            AppSheetBody {
                ForEach(0..<40) { index in
                    AppMessageBanner(message: "Finding \(index): evidence and surrounding code context remain readable.")
                }
            }
            Divider()
            AppSheetFooter { Button("Retry") {} }
        }
        .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: appearance == "increased-contrast"
            ? .accessibilityHighContrastDarkAqua : (appearance == "light" ? .aqua : .darkAqua))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.height == 560)
        let scrolls = descendants(host).compactMap { $0 as? NSScrollView }
        #expect(!scrolls.isEmpty)
        let scroll = try #require(scrolls.first)
        #expect(scroll.bounds.height > 0 && scroll.bounds.height < host.bounds.height)
        let document = try #require(scroll.documentView)
        #expect(document.bounds.height > scroll.contentView.bounds.height)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: "/private/tmp/verdi-architecture-design")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "sheet-\(appearance).png"))
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}

@Suite("Local clone notice layout")
@MainActor
struct LocalCloneNoticeLayoutTests {
    @Test("The no-clone notice cannot inflate a column's minimum height at zero width",
          arguments: [0.0, 400.0, 900.0])
    func minimumHeight(_ width: Double) {
        _ = NSApplication.shared
        let store = ConfigurationStore(repositoriesStorage: NoticeMemoryStorage())
        store.addRepository(ConfiguredRepository(displayName: "repo", owner: "fixture", repoName: "repo"))
        let host = NSHostingView(rootView: LocalCloneNotice(repoPath: "fixture/repo", configStore: store)
            .frame(width: width))
        let height = host.fittingSize.height
        #expect(height.isFinite && height > 0 && height < 250)
    }
}

/// Accessed only by its MainActor-owned store.
private final class NoticeMemoryStorage: StorageProvider, @unchecked Sendable {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}
