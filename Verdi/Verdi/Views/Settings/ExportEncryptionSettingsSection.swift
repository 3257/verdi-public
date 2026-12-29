import SwiftUI
import AppKit

/// Password values are view/session state only. Preferences store switches, never secrets.
struct ExportEncryptionSettingsSection: View {
    let repositories: [ConfiguredRepository]
    @State private var enabled = ReviewNotesSyncSettings.encryptExports
    @State private var password = ""
    @State private var confirmation = ""
    @State private var remember = ReviewNotesSyncSettings.rememberExportPassword
    @State private var busy = false
    @State private var message: String?
    @State private var showArchiveFiles = false
    @State private var unlockRequest: UnlockRequest?
    @State private var clearSecretsRequest: UUID?
    private struct UnlockRequest {
        let id = UUID()
        let password: String
        let remember: Bool
        let dedicated: Bool
        let directories: [URL]
    }
    private var session: ExportEncryptionSession { .shared }

    var body: some View {
        Section {
            SettingsToggle("Encrypt exported files", isOn: $enabled)
                .toggleStyle(.switch)
                .onChange(of: enabled) { _, value in
                    ReviewNotesSyncSettings.encryptExports = value
                    message = nil
                }
                .disabled(busy)
            if enabled {
                SettingsSearchableText(session.password == nil ? "Exports are locked until a password is available." : "Exports are unlocked for this session.")
                    .font(AppTypography.font(.callout))
                SettingsSecureField("Export password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("export-encryption-password")
                SettingsSecureField("Confirm password", text: $confirmation)
                    .textFieldStyle(.roundedBorder)
                SettingsToggle("Remember in Keychain", isOn: $remember)
                    .toggleStyle(.switch)
                HStack {
                    SettingsButton("Unlock exports", action: unlock)
                        .disabled(busy || password.isEmpty || password != confirmation)
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    SettingsButton("Forget saved password", action: forget)
                        .disabled(busy)
                }
                SettingsSearchableText("Use the same password to read this archive on another Mac. Keep a recovery copy outside Verdi. Forgetting or losing the Keychain entry pauses exports; your local notes, feedback and reviews remain available.")
                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SettingsSearchableText("Choose a fresh archive folder. Existing plaintext files and history are preserved and require a separate migration. Encryption happens before writing to Git, including automatic exports.")
                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SettingsButton("Read archive files…") { showArchiveFiles = true }
                    .disabled(busy)
                    .accessibilityIdentifier("read-encrypted-archive-files")
            SettingsSearchableText("To read one file outside Verdi: unlock the archive, choose Read archive files, select a record, then Save readable copy. Save it outside Git, such as Downloads. The copy is unencrypted; the archive stays encrypted. Read back instead merges records into Verdi.")
                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = session.problem ?? message {
                AppMessageBanner(message: problem, tone: session.problem == nil ? .neutral : .destructive)
            }
        } header: {
            SettingsLabel("Export encryption", systemImage: "lock.shield")
        } footer: {
            SettingsSearchableText("Encryption protects the Git copies. Application Support remains readable locally and is never re-encrypted or deleted by this setting. Anyone holding an archive can guess passwords offline, so use a strong passphrase.")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
        }
        .task {
            if enabled, session.password == nil {
                do { _ = try session.resolvedPassword() }
                catch { message = error.localizedDescription }
            }
        }
        .task(id: unlockRequest?.id) {
            guard let request = unlockRequest else { return }
            defer { busy = false; unlockRequest = nil }
            do {
                let keychainProblem = try await GitExportWorker.shared.unlock(directories: request.directories,
                    password: request.password, dedicated: request.dedicated, remember: request.remember)
                try Task.checkCancellation()
                session.unlock(request.password)
                ReviewNotesSyncSettings.rememberExportPassword = request.remember && keychainProblem == nil
                password = ""; confirmation = ""
                message = keychainProblem ?? "Exports unlocked. Keep your recovery password outside the app."
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
        .task(id: clearSecretsRequest) {
            guard clearSecretsRequest != nil else { return }
            await GitExportWorker.shared.clearSecrets()
            clearSecretsRequest = nil
        }
        .sheet(isPresented: $showArchiveFiles) {
            ReadableArchiveFilesSheet(repositories: repositories)
        }
    }

    private func unlock() {
        let directories: [URL]
        do { directories = try GitExportFiles.configuredDirectories(repositories: repositories) }
        catch { message = error.localizedDescription; return }
        busy = true
        unlockRequest = UnlockRequest(password: password, remember: remember,
                                      dedicated: ReviewNotesSyncSettings.mode == .dedicated, directories: directories)
    }

    private func forget() {
        do {
            try ExportPasswordKeychain.forget()
            session.lock()
            clearSecretsRequest = UUID()
            ReviewNotesSyncSettings.rememberExportPassword = false
            remember = false
            message = "Saved export password removed. Local records are unchanged; enter the password again to use encrypted exports."
        } catch { message = "Could not remove the saved export password from Keychain. Local records are unchanged." }
    }
}

/// Authenticates the archive before exposing individual logical files. Readable copies are
/// explicit user exports, never replacements for the encrypted Git records.
private struct ReadableArchiveFilesSheet: View {
    let repositories: [ConfiguredRepository]
    @Environment(\.dismiss) private var dismiss
    private struct Entry: Identifiable {
        let id = UUID()
        let file: EncryptedGitArchive.File
    }
    private struct SaveRequest {
        let id = UUID()
        let file: EncryptedGitArchive.File
        let destination: URL
    }
    @State private var entries: [Entry] = []
    @State private var directories: [URL] = []
    @State private var selected: UUID?
    @State private var loading = true
    @State private var problem: String?
    @State private var messageTone: AppStatusTone = .destructive
    @State private var saveRequest: SaveRequest?
    @State private var savedCopy: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSheetHeader(title: "Read archive files") {
                SettingsButton("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
            }
            Divider()
            SettingsSearchableText("Select a file by its original name. Save readable copy writes only the selected record into a separate, unencrypted copy outside Git.")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary).padding()
            if loading {
                AppLoadingStateView(label: "Unlocking archive…")
            } else {
                List(entries, selection: $selected) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        SettingsSearchableText(entry.file.path).lineLimit(2)
                        SettingsSearchableText(ByteCountFormatter.string(fromByteCount: Int64(entry.file.data.count), countStyle: .file))
                            .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    }.tag(entry.id)
                }
                .overlay {
                    if entries.isEmpty { ContentUnavailableView("No archive files", systemImage: "doc") }
                }
            }
            Divider()
            AppSheetFooter {
                if let problem {
                    AppMessageBanner(message: problem, tone: messageTone)
                        .accessibilityIdentifier("read-archive-files-error")
                }
                HStack {
                    SettingsButton("Save readable copy…", action: chooseCopyDestination)
                        .buttonStyle(.borderedProminent)
                        .disabled(selected == nil || loading || saveRequest != nil)
                    if saveRequest != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    if let savedCopy {
                        SettingsButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([savedCopy]) }
                    }
                }
            }
        }
        .frame(width: 740, height: 560)
        .accessibilityIdentifier("read-archive-files-sheet")
        .task {
            defer { loading = false }
            do {
                let password = try ExportEncryptionSession.shared.resolvedPassword()
                let archives = try GitExportFiles.configuredDirectories(repositories: repositories)
                var loaded: [Entry] = []
                for archive in archives {
                    let files = try await GitExportWorker.shared.readFiles(directory: archive, password: password)
                    loaded += files.map { Entry(file: $0) }
                }
                try Task.checkCancellation()
                directories = archives
                entries = loaded.sorted { $0.file.path.localizedStandardCompare($1.file.path) == .orderedAscending }
            } catch { if !Task.isCancelled { messageTone = .destructive; problem = error.localizedDescription } }
        }
        .task(id: saveRequest?.id) {
            guard let request = saveRequest else { return }
            defer { saveRequest = nil }
            do {
                try await GitExportWorker.shared.saveReadable(request.file, to: request.destination, archives: directories)
                try Task.checkCancellation()
                savedCopy = request.destination
                messageTone = .success
                problem = "Readable copy saved. It is unencrypted; keep it outside the Git archive."
            } catch { if !Task.isCancelled { messageTone = .destructive; problem = error.localizedDescription } }
        }
    }

    private func chooseCopyDestination() {
        guard let entry = entries.first(where: { $0.id == selected }), let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = URL(fileURLWithPath: entry.file.path).lastPathComponent
        panel.message = "Save an unencrypted readable copy outside the archive and outside Git."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            saveRequest = SaveRequest(file: entry.file, destination: destination)
        }
    }
}
