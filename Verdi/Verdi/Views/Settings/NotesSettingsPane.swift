import AppKit
import SwiftUI

/// Asks where the review notes are mirrored, and records the answer. Shared, because the Health
/// pane offers the same fix where the problem is noticed.
enum NotesFolderPicker {
    /// Presents a native sheet owned by Settings. Cancellation never mutates the saved folder.
    @MainActor
    static func choose(completion: @escaping (String?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the folder the review notes are mirrored into"
        SettingsFolderPanel.present(panel) { response in
            guard response == .OK, let url = panel.url else {
                completion(nil)
                return
            }
            ReviewNotesSyncSettings.dedicatedPath = url.path
            completion(url.path)
        }
    }
}

/// Presents system folder panels as sheets attached to the Settings window instead of app-modal
/// windows, so cancelling the panel only dismisses the panel.
@MainActor
enum SettingsFolderPanel {
    static func present(_ panel: NSOpenPanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window = NSApp.keyWindow else {
            completion(.cancel)
            return
        }
        panel.beginSheetModal(for: window, completionHandler: completion)
    }
}

/// Settings → Notes & Findings: what the app has learned about reviewing your repositories, and where that
/// knowledge is mirrored so it outlives the app.
struct NotesSettingsPane: View {
    @Environment(\.settingsSearchScope) private var searchScope
    private var store = ReviewNotesStore.shared
    private var configStore = ConfigurationStore.shared

    @State private var syncEnabled = ReviewNotesSyncSettings.enabled
    @State private var mode = ReviewNotesSyncSettings.mode
    @State private var dedicatedPath = ReviewNotesSyncSettings.dedicatedPath
    @State private var repositoryFolder = ReviewNotesSyncSettings.repositoryFolder
    @State private var exportOnChange = ReviewNotesSyncSettings.exportOnChange
    @State private var feedbackEnabled = ReviewNotesSyncSettings.feedbackEnabled
    @State private var ledgerEnabled = ReviewNotesSyncSettings.ledgerEnabled
    @State private var documentsEnabled = ReviewNotesSyncSettings.documentsEnabled
    @State private var notesEnabled = ReviewNotesSyncSettings.notesEnabled
    @State private var commitPolicy = ReviewNotesSyncSettings.commitPolicy
    @State private var isWriting = false
    @State private var operationLabel = "Writing"
    @State private var writeRequestID: UUID?
    @State private var writeOperation: (@MainActor () async -> Void)?
    @State private var lastResult: String?
    @State private var editing: ReviewNote?
    @State private var syncStatus = "Checking mirror folder…"

    private struct StatusRequest: Equatable {
        let enabled: Bool
        let mode: ReviewNotesSyncMode
        let path: String
        let folder: String
        let repositories: [ConfiguredRepository]
        let notes: [ReviewNote]
        let lastResult: String?
    }

    private var statusRequest: StatusRequest {
        StatusRequest(enabled: syncEnabled, mode: mode, path: dedicatedPath,
                      folder: repositoryFolder, repositories: configStore.repositories,
                      notes: store.all, lastResult: lastResult)
    }

    var body: some View {
        Form {
            if let error = store.persistenceError {
                Section {
                    AppMessageBanner(message: error, tone: .destructive,
                        actionTitle: store.hasUnsavedChanges ? "Retry saving notes" : nil,
                        action: store.hasUnsavedChanges ? { store.retrySave() } : nil)
                        .accessibilityIdentifier("notes-save-error")
                }
            }
            NotesListSection(store: store, configStore: configStore, editing: $editing)
                .id("notes.list")
                .settingsSearchSection("notes.list")

            if syncEnabled {
                ExportEncryptionSettingsSection(repositories: configStore.repositories)
                    .id("notes.encryption")
                    .settingsSearchSection("notes.encryption")
            } else if searchScope.anchors.contains("notes.encryption") {
                Section {
                    SettingsSearchableText("Enable git mirror to configure export encryption and archive passwords.")
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsLabel("Export encryption", systemImage: "lock.shield")
                }
                .id("notes.encryption")
                .settingsSearchSection("notes.encryption")
            }

            // MARK: - Sync

            Section {
                Toggle(isOn: $syncEnabled) {
                    SettingsSearchableText("Enable git mirror")
                }
                    .toggleStyle(.switch)
                    .onChange(of: syncEnabled) { _, value in ReviewNotesSyncSettings.enabled = value }

                if syncEnabled {
                    Picker(selection: $mode) {
                        ForEach(ReviewNotesSyncMode.allCases) { option in
                            SettingsSearchableText(option.label).tag(option)
                        }
                    } label: {
                        SettingsSearchableText("Where")
                    }
                    .onChange(of: mode) { _, value in
                        ReviewNotesSyncSettings.mode = value
                        feedbackEnabled = ReviewNotesSyncSettings.feedbackEnabled
                        ledgerEnabled = ReviewNotesSyncSettings.ledgerEnabled
                    }
                    SettingsSearchableText(mode.explanation)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    switch mode {
                    case .dedicated:
                        HStack {
                            SettingsTextField("Notes folder", text: $dedicatedPath, prompt: "~/Developer/review-notes")
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: dedicatedPath) { _, value in ReviewNotesSyncSettings.dedicatedPath = value }
                            SettingsButton("Choose…", action: chooseFolder)
                        }
                    case .inRepository:
                        SettingsTextField("Folder in each repository", text: $repositoryFolder, prompt: ReviewNotesSyncSettings.defaultFolderName)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: repositoryFolder) { _, value in ReviewNotesSyncSettings.repositoryFolder = value }
                    }

                    SettingsPicker("After writing", selection: $commitPolicy) {
                        ForEach(ReviewNotesCommitPolicy.allCases) { option in
                            SettingsSearchableText(option.label).tag(option)
                        }
                    }
                    .onChange(of: commitPolicy) { _, value in ReviewNotesSyncSettings.commitPolicy = value }

                    SettingsToggle("Write after every change", isOn: $exportOnChange)
                        .toggleStyle(.switch)
                        .onChange(of: exportOnChange) { _, value in ReviewNotesSyncSettings.exportOnChange = value }

                    SettingsToggle("Notes — conventions and review guidance", isOn: $notesEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: notesEnabled) { _, value in
                            ReviewNotesSyncSettings.notesEnabled = value
                            if value, syncEnabled { writeNotesNow() }
                        }

                    SettingsToggle("Feedback — accepted and rejected findings", isOn: $feedbackEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: feedbackEnabled) { _, value in
                            ReviewNotesSyncSettings.feedbackEnabled = value
                            if value, syncEnabled { writeFeedbackNow() }
                        }
                    SettingsSearchableText("Includes quoted finding text and file paths. On by default inside each repository's .review folder; off for a separate notes repository.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    SettingsToggle("Review ledger — dates, models, usage, counts and verdicts", isOn: $ledgerEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: ledgerEnabled) { _, value in
                            ReviewNotesSyncSettings.ledgerEnabled = value
                            if value, syncEnabled { writeLedgerNow() }
                        }
                    SettingsSearchableText("Review and verification-run metadata: dates, models, usage, counts and verdicts. Shared bundle usage is counted once. Detailed evidence and activity stay local; the ledger contains no review text, diffs or code. On by default inside each repository's .review folder; off for a separate notes repository.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    SettingsToggle("Review documents — full review text and context", isOn: $documentsEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: documentsEnabled) { _, value in
                            ReviewNotesSyncSettings.documentsEnabled = value
                            if value, syncEnabled { writeDocumentsNow() }
                        }
                    SettingsSearchableText("Copies full review markdown, which may quote code and include file paths, into a per-repository documents folder. Off by default; documents are archived in Git and are not imported into the review list.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    SettingsSearchableText(syncStatus)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        SettingsButton(isWriting && operationLabel == "Writing" ? "Writing…" : "Write now", action: writeNow)
                        if isWriting { ProgressView().controlSize(.small) }
                        SettingsButton(isWriting && operationLabel == "Reading" ? "Reading…" : "Read back", action: readBack)
                        Spacer()
                        if let lastResult {
                            SettingsSearchableText(lastResult)
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                SettingsLabel("Sync", systemImage: "arrow.triangle.2.circlepath")
            } footer: {
                SettingsSearchableText("The JSON in Application Support stays the source of truth. Each selected record type is copied into the chosen git folder. Feedback and full review documents may include quoted code and file paths. Pushing only happens when you choose it.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("notes.sync")
            .settingsSearchSection("notes.sync")
        }
        .formStyle(.grouped)
        .disabled(isWriting)
        .task(id: writeRequestID) {
            guard writeRequestID != nil, let operation = writeOperation else { return }
            defer { isWriting = false; writeOperation = nil; writeRequestID = nil }
            await operation()
        }
        .task(id: statusRequest) {
            guard !Task.isCancelled else { return }
            syncStatus = ReviewNotesSync.status(repositories: configStore.repositories)
        }
        .sheet(item: $editing) { note in
            NoteEditorSheet(note: note, store: store, repositories: configStore.repositories)
        }
    }

    private func performWrite(label: String = "Writing", _ operation: @escaping @MainActor () async -> Void) {
        guard !isWriting else { return }
        isWriting = true
        operationLabel = label
        lastResult = "\(label) selected records…"
        writeOperation = operation
        writeRequestID = UUID()
    }

    private func writeNotesNow() {
        performWrite {
            let result = await ReviewNotesSync.export(store: store, repositories: configStore.repositories)
            lastResult = result.problems.first ?? result.summary
        }
    }

    private func writeNow() { performWrite { await writeNowAsync() } }

    private func writeNowAsync() async {
        let notes = await ReviewNotesSync.export(store: store, repositories: configStore.repositories)
        var summaries = [notes.summary]
        if let problem = notes.problems.first { lastResult = problem; return }
        if ledgerEnabled {
            let ledger = await ReviewLedgerSync.export(repositories: configStore.repositories)
            summaries.append(ledger.summary)
            if let problem = ledger.problems.first { lastResult = problem; return }
        }
        if feedbackEnabled {
            let feedback = await ReviewMemorySync.export(repositories: configStore.repositories)
            summaries.append(feedback.summary)
            if let problem = feedback.problems.first { lastResult = problem; return }
        }
        if documentsEnabled {
            let documents = await ReviewDocumentSync.export(repositories: configStore.repositories)
            summaries.append(documents.summary)
            if let problem = documents.problems.first { lastResult = problem; return }
        }
        lastResult = notes.problems.first ?? summaries.joined(separator: " · ")
    }

    private func writeDocumentsNow() { performWrite { await writeDocumentsNowAsync() } }

    private func writeDocumentsNowAsync() async {
        let result = await ReviewDocumentSync.export(repositories: configStore.repositories)
        lastResult = result.problems.first ?? result.summary
    }

    private func writeLedgerNow() { performWrite { await writeLedgerNowAsync() } }

    private func writeLedgerNowAsync() async {
        let result = await ReviewLedgerSync.export(repositories: configStore.repositories)
        lastResult = result.problems.first ?? result.summary
    }

    private func writeFeedbackNow() { performWrite { await writeFeedbackNowAsync() } }

    private func writeFeedbackNowAsync() async {
        let result = await ReviewMemorySync.export(repositories: configStore.repositories)
        lastResult = result.problems.first ?? result.summary
    }

    private func readBack() { performWrite(label: "Reading") { await readBackAsync() } }

    private func readBackAsync() async {
        let snapshots: [String: [EncryptedGitArchive.File]]
        do { snapshots = try await GitExportFiles.preflightImportAsync(repositories: configStore.repositories) }
        catch { lastResult = error.localizedDescription; return }
        guard !Task.isCancelled else { return }
        let notes = ReviewNotesSync.importNotes(store: store, repositories: configStore.repositories, snapshots: snapshots)
        var summaries = [notes.summary]
        if let problem = notes.problems.first { lastResult = problem; return }
        if ledgerEnabled {
            let counts = await GitExportWorker.shared.ledgerCounts(repositories: configStore.repositories, password: ExportEncryptionSession.shared.password)
            guard !Task.isCancelled else { return }
            let ledgerCount = counts.reviews
            if ledgerCount > 0 { summaries.append("\(ledgerCount) review summaries available") }
            let verificationCount = counts.verifications
            if verificationCount > 0 { summaries.append("\(verificationCount) verification runs available") }
        }
        if feedbackEnabled {
            let feedback = ReviewMemorySync.importRecords(repositories: configStore.repositories, snapshots: snapshots)
            summaries.append(feedback.summary)
            if let problem = feedback.problems.first { lastResult = problem; return }
        }
        if documentsEnabled {
            let documents = ReviewDocumentSync.importDocuments(repositories: configStore.repositories, snapshots: snapshots)
            summaries.append(documents.summary)
            if let problem = documents.problems.first { lastResult = problem; return }
        }
        lastResult = notes.problems.first ?? summaries.joined(separator: " · ")
    }

    private func chooseFolder() {
        NotesFolderPicker.choose { path in
            guard let path else { return }
            dedicatedPath = path
        }
    }
}

// MARK: - List

private struct NotesListSection: View {
    let store: ReviewNotesStore
    let configStore: ConfigurationStore
    @Binding var editing: ReviewNote?

    var body: some View {
        Section {
            if store.live.isEmpty {
                SettingsSearchableText("No notes yet. A note is one thing you have learned about reviewing a repository: a convention to enforce, or something not worth flagging again.")
                    .font(AppTypography.font(.callout))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(store.live) { note in
                    Button {
                        editing = note
                    } label: {
                        NoteRow(note: note)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        SettingsButton("Edit…") { editing = note }
                        SettingsButton(note.isEnabled ? "Turn off" : "Turn on") {
                            var updated = note
                            updated.isEnabled.toggle()
                            store.update(updated)
                        }
                        Divider()
                        SettingsButton("Delete", role: .destructive) { store.delete(id: note.id) }
                    }
                }
            }
            SettingsButton("Add a note", systemImage: "plus") {
                editing = ReviewNote(repoPath: configStore.repositories.first?.repoPath, text: "")
            }
        } header: {
            SettingsLabel("Notes", systemImage: "text.book.closed")
        } footer: {
            SettingsSearchableText("Notes are the app's own knowledge, separate from anything the configured review provider loads. Which of them reach a review depends on the repository and the files a pull request touches.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .settingsSearchContent(store.live.flatMap { [$0.text, $0.repoPath ?? "every repository"] + $0.covers },
                               anchor: "notes.list")
    }
}

private struct NoteRow: View {
    let note: ReviewNote

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsSearchableText(note.text.isEmpty ? "Empty note" : note.text)
                .font(AppTypography.font(.callout))
                .foregroundStyle(note.isEnabled ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                SettingsSearchableText(note.repoPath ?? "every repository")
                if !note.covers.isEmpty {
                    SettingsSearchableText("·")
                    SettingsSearchableText(note.covers.joined(separator: ", "))
                        .lineLimit(1)
                }
                SettingsSearchableText("·")
                SettingsSearchableText(note.origin.label)
                if !note.isEnabled {
                    SettingsSearchableText("·")
                    SettingsSearchableText("off")
                }
            }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

// MARK: - Editor

private struct NoteEditorSheet: View {
    @State var note: ReviewNote
    let store: ReviewNotesStore
    let repositories: [ConfiguredRepository]

    @State private var coversText: String = ""
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { !store.all.contains { $0.id == note.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SettingsSearchableText(isNew ? "New note" : "Edit note")
                    .font(AppTypography.font(.title3).bold())
                Spacer()
                SettingsButton("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            Form {
                Section {
                    TextEditor(text: $note.text)
                        .font(AppTypography.font(.body))
                        .frame(minHeight: 90)
                } header: {
                    SettingsSearchableText("The rule")
                } footer: {
                    SettingsSearchableText("Written as you would say it to a reviewer, for example \"Completion handlers stay in the networking module for parity with older clients; do not suggest async/await here.\"")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }

                Section {
                    SettingsPicker("Repository", selection: Binding(get: { note.repoPath ?? "" }, set: { note.repoPath = $0.isEmpty ? nil : $0 })) {
                        SettingsSearchableText("Every repository").tag("")
                        ForEach(repositories, id: \.repoPath) { repository in
                            SettingsSearchableText(repository.repoPath).tag(repository.repoPath)
                        }
                    }
                    SettingsTextField("Covers", text: $coversText, prompt: "Packages/Networking/**, **/Services/*Service.swift")
                        .textFieldStyle(.roundedBorder)
                    SettingsToggle("Feed this note to reviews", isOn: $note.isEnabled)
                        .toggleStyle(.switch)
                } header: {
                    SettingsSearchableText("Where it applies")
                } footer: {
                    SettingsSearchableText("Leave Covers empty for the whole repository. Globs accept * within a folder and ** across folders.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if !isNew {
                    SettingsButton("Delete", role: .destructive) {
                        store.delete(id: note.id)
                        dismiss()
                    }
                }
                Spacer()
                SettingsButton("Save") {
                    note.covers = RepositoryReviewGuidance.parseFiles(coversText)
                    if isNew { store.add(note) } else { store.update(note) }
                    if ReviewNotesSyncSettings.enabled && ReviewNotesSyncSettings.exportOnChange {
                        AutomaticReviewExports.shared.enqueue("notes") {
                            _ = await ReviewNotesSync.export(store: store, repositories: repositories)
                        }
                    }
                    if !store.hasUnsavedChanges { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
            if let error = store.persistenceError {
                AppMessageBanner(message: error, tone: .destructive,
                    actionTitle: store.hasUnsavedChanges ? "Retry saving notes" : nil,
                    action: store.hasUnsavedChanges ? { store.retrySave() } : nil)
                    .padding(.horizontal, AppSpacing.pane)
            }
        }
        .frame(width: 560, height: 520)
        .onAppear { coversText = note.covers.joined(separator: ", ") }
    }
}
