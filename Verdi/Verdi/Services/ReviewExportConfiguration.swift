import Foundation

/// Immutable configuration for one export/import operation. A task-local scope lets existing
/// sync readers and async workers use the same snapshot without changing global preferences.
/// Tests supply their own values; password is memory-only and never Codable or logged.
struct ReviewExportConfiguration: Sendable {
    var enabled = false
    var notesEnabled = true
    var feedbackEnabled = false
    var ledgerEnabled = false
    var documentsEnabled = false
    var mode: ReviewNotesSyncMode = .dedicated
    var dedicatedPath = ""
    var repositoryFolder = ".review"
    var exportOnChange = false
    var commitPolicy: ReviewNotesCommitPolicy = .never
    var encryptExports = false
    var rememberExportPassword = false
    var password: String?
    var usesSessionPassword = false

    @MainActor static func current() -> Self {
        Self(enabled: ReviewNotesSyncSettings.enabled, notesEnabled: ReviewNotesSyncSettings.notesEnabled,
             feedbackEnabled: ReviewNotesSyncSettings.feedbackEnabled, ledgerEnabled: ReviewNotesSyncSettings.ledgerEnabled,
             documentsEnabled: ReviewNotesSyncSettings.documentsEnabled, mode: ReviewNotesSyncSettings.mode,
             dedicatedPath: ReviewNotesSyncSettings.dedicatedPath, repositoryFolder: ReviewNotesSyncSettings.repositoryFolder,
             exportOnChange: ReviewNotesSyncSettings.exportOnChange, commitPolicy: ReviewNotesSyncSettings.commitPolicy,
             encryptExports: ReviewNotesSyncSettings.encryptExports, rememberExportPassword: ReviewNotesSyncSettings.rememberExportPassword,
             usesSessionPassword: true)
    }
}

enum ReviewExportContext {
    @TaskLocal static var configuration: ReviewExportConfiguration?
}
