import AppKit
import SwiftUI
import SessionReplayKit

/// Debug settings tab for session logs and diagnostics
struct DebugSettingsTab: View {
    @State private var showCopiedToast = false
    @State private var copiedFormat: String = ""

    // Session state snapshot (updated periodically from actor)
    @State private var snapshot: SessionSnapshot = .empty
    @State private var isRecordingEnabled = true
    @State private var maxEvents = 1000

    // Timer to refresh statistics (separate windows don't share observation context)
    private let refreshTimer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            SettingsSection("Session Recording") {
                sessionRecordingSection
            }
            .id("debug.recording")
            .settingsSearchSection("debug.recording")

            SettingsSection("Export Session Logs") {
                exportSection
            }
            .id("debug.export")
            .settingsSearchSection("debug.export")

            SettingsSection("Session Statistics") {
                statisticsSection
            }
            .id("debug.statistics")
            .settingsSearchSection("debug.statistics")

            RecentCommandsSection()
                .id("debug.commands")
                .settingsSearchSection("debug.commands")

            #if DEBUG
            SettingsSection("Crash Reporting") {
                crashReportingSection
            }
            .id("debug.crashes")
            .settingsSearchSection("debug.crashes")
            #endif

        }
        .formStyle(.grouped)
        .overlay(alignment: .bottom) {
            if showCopiedToast {
                copiedToastView
            }
        }
        .task {
            await refreshSnapshot()
        }
        .onReceive(refreshTimer) { _ in
            Task {
                await refreshSnapshot()
            }
        }
    }

    // MARK: - Snapshot Refresh

    private func refreshSnapshot() async {
        snapshot = await SessionRecorder.shared.snapshot
        isRecordingEnabled = await SessionRecorder.shared.isEnabled
        maxEvents = await SessionRecorder.shared.maxEvents
    }

    // MARK: - Session Recording Section

    private var sessionRecordingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: isRecordingEnabled ? "record.circle" : "record.circle.fill")
                    .foregroundStyle(isRecordingEnabled ? Color.appError : .secondary)
                SettingsSearchableText("Recording is \(isRecordingEnabled ? "enabled" : "disabled")")
                Spacer()
                SettingsToggle("", isOn: $isRecordingEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .onChange(of: isRecordingEnabled) { _, newValue in
                    Task {
                        await SessionRecorder.shared.setEnabled(newValue)
                    }
                }
            }

            SettingsSearchableText("When enabled, user actions, screen views, and operations are recorded for debugging.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Export Section

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSearchableText("Copy session logs to the clipboard for debugging.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    Task {
                        await SessionRecorder.shared.copyToClipboard()
                        showCopied("JSONL")
                    }
                } label: {
                    SettingsLabel("Copy as JSONL", systemImage: "doc.on.clipboard")
                }
                .help("Copy as JSON Lines for inspection or import into another tool")

                Button {
                    Task {
                        await SessionRecorder.shared.copyReadableToClipboard()
                        showCopied("Text")
                    }
                } label: {
                    SettingsLabel("Copy as Text", systemImage: "doc.plaintext")
                }
                .help("Copy as human-readable text log")

                Button {
                    Task {
                        let report = await BugReport.compose()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        showCopied("Bug report")
                    }
                } label: {
                    SettingsLabel("Copy bug report", systemImage: "ladybug")
                }
                .help("Versions, settings, Health results, recent commands and the session log in one block, with home paths, e-mails and tokens removed")
            }

            SettingsSearchableText("The bug report leaves out your home folder name, e-mail addresses, account names and tokens. Repository names and PR numbers stay in, since a report without them cannot be acted on; check the text before sharing it outside your team.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Statistics Section

    private var statisticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SettingsLabel("Events in buffer", systemImage: "list.bullet")
                Spacer()
                SettingsSearchableText("\(snapshot.events.count) / \(maxEvents)")
                    .foregroundStyle(.secondary)
            }

            HStack {
                SettingsLabel("Total recorded", systemImage: "number")
                Spacer()
                SettingsSearchableText("\(snapshot.totalEventsRecorded)")
                    .foregroundStyle(.secondary)
            }

            HStack {
                SettingsLabel("Current screen", systemImage: "rectangle.on.rectangle")
                Spacer()
                SettingsSearchableText(snapshot.currentScreen.name)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Button(role: .destructive) {
                Task {
                    await SessionRecorder.shared.clear()
                    await refreshSnapshot()
                }
            } label: {
                SettingsLabel("Clear Session Logs", systemImage: "trash")
            }
        }
    }

    // MARK: - Crash Reporting Section

    #if DEBUG
    private var crashReportingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SettingsLabel("Sentry Status", systemImage: "flame")
                Spacer()
                SettingsSearchableText(CrashReportingService.shared.isConfigured ? "Connected" : "Not Configured")
                    .foregroundStyle(CrashReportingService.shared.isConfigured ? Color.appSuccess : Color.appWarning)
            }

            SettingsSearchableText("Test non-fatal reporting or trigger a test crash. The crash test will terminate the app.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    let testError = NSError(
                        domain: "com.verdi.test",
                        code: 42,
                        userInfo: [NSLocalizedDescriptionKey: "Test non-fatal error from Debug settings"]
                    )
                    CrashReportingService.shared.recordError(testError, userInfo: ["source": "DebugSettingsTab"])
                    CrashReportingService.shared.log("Test log message from Debug settings")
                } label: {
                    SettingsLabel("Log Non-Fatal Error", systemImage: "exclamationmark.triangle")
                }

                Button(role: .destructive) {
                    CrashReportingService.shared.triggerTestCrash()
                } label: {
                    SettingsLabel("Test Crash", systemImage: "bolt.fill")
                }
            }
        }
    }
    #endif

    // MARK: - Toast

    private var copiedToastView: some View {
        SettingsSearchableText("\(copiedFormat) copied to clipboard")
            .font(AppTypography.font(.callout))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
            .shadow(radius: 4)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func showCopied(_ format: String) {
        copiedFormat = format
        withAnimation(.easeInOut(duration: 0.2)) {
            showCopiedToast = true
        }

        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.easeInOut(duration: 0.2)) {
                showCopiedToast = false
            }
        }
    }
}

#Preview {
    DebugSettingsTab()
        .frame(width: 500, height: 400)
}


// MARK: - Recent commands

/// The last external commands the app ran, newest first, each copyable as a Terminal line
struct RecentCommandsSection: View {
    @State private var log = CommandLog.shared
    @State private var onlyFailures = false

    private var shown: [CommandRecord] {
        RecentCommandSelection.shown(log.records, onlyFailures: onlyFailures)
    }

    var body: some View {
        Section {
            if log.records.isEmpty {
                SettingsSearchableText("Nothing run yet in this session.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    SettingsToggle("Failures only", isOn: $onlyFailures)
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("debug-command-failures-only")
                    Spacer()
                    SettingsButton("Copy all shown") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(shown.map(\.shellLine).joined(separator: "\n"), forType: .string)
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("debug-command-copy-shown")
                    SettingsButton("Clear") { log.clear() }
                        .controlSize(.small)
                        .accessibilityIdentifier("debug-command-clear")
                }
                ForEach(shown) { record in
                    CommandRow(record: record)
                }
            }
        } header: {
            SettingsLabel("Recent Commands", systemImage: "terminal")
        } footer: {
            SettingsSearchableText("Every gh, git and provider command the app launched, with its exit status. The prompt body and tokens are left out. Copy a line and run it in Terminal to see the raw answer; the same environment rules apply (GitHub connection mode and provider configuration).")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

private struct CommandRow: View {
    let record: CommandRecord

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                SettingsSearchableText(record.shellLine)
                    .font(AppTypography.font(.caption).monospaced())
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("debug-command-line-\(record.id.uuidString)")
                HStack(spacing: 6) {
                    SettingsSearchableText(record.startedAt.formatted(date: .omitted, time: .standard))
                    if let duration = record.duration { SettingsSearchableText("\(duration.formatted(.number.precision(.fractionLength(1)))) s") }
                    if let status = record.status { SettingsSearchableText(status == 0 ? "ok" : "exit \(status)") }
                    else { SettingsSearchableText("running") }
                }
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
            }
            Spacer()
            SettingsButton("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(record.shellLine, forType: .string)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private var icon: String {
        if record.isRunning { return "hourglass" }
        return (record.status ?? 0) == 0 ? "checkmark.circle" : "xmark.octagon"
    }

    private var tint: Color {
        if record.isRunning { return .secondary }
        return (record.status ?? 0) == 0 ? Color.appSuccess : Color.appError
    }
}
