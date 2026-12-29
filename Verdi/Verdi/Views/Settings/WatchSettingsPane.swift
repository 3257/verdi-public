import AppKit
import SwiftUI

/// Settings → Watch: the PR watcher, notification permission and saved-query reminders
struct WatchSettingsPane: View {
    @State private var savedQueryStore = SavedQueryStore()
    @State private var notificationStatus = "Checking..."
    @State private var testingQueryId: UUID?
    @Environment(\.settingsSearchScope) private var searchScope

    var body: some View {
        Form {
            // MARK: - Watch

            PRWatchSettingsSection()
                .id("watch.schedule")
                .settingsSearchSection("watch.schedule")

            // MARK: - Notifications

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: notificationStatus == "Authorized" ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(notificationStatus == "Authorized" ? Color.appSuccess : Color.appWarning)
                        SettingsSearchableText("Status: \(notificationStatus)")
                        Spacer()
                        if notificationStatus == "Denied" {
                            // macOS shows the permission prompt once; after a denial only System Settings can turn it back on
                            SettingsButton("Open System Settings", systemImage: "gear") {
                                openNotificationSettings()
                            }
                            .buttonStyle(.bordered)
                            SettingsButton("Re-check") {
                                Task { await checkNotificationStatus() }
                            }
                            .buttonStyle(.bordered)
                        } else if notificationStatus != "Authorized" {
                            SettingsButton("Request Permission") {
                                Task {
                                    _ = await NotificationManagerFactory.makeShared().requestAuthorization()
                                    await checkNotificationStatus()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    if notificationStatus == "Denied" {
                        SettingsSearchableText("Notifications were declined earlier, so macOS will not ask again. In System Settings → Notifications, find Verdi, allow notifications, then press Re-check. Reviews, the watcher and reminders all use this permission.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                    }

                }
            } header: {
                SettingsLabel("Notifications", systemImage: "bell")
            } footer: {
                SettingsSearchableText("Schedule weekly reminders for status updates and planning sessions.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("watch.notifications")
            .settingsSearchSection("watch.notifications")

            // Only show section if there are saved queries with reminders
            if !reminderQueries.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(reminderQueries, id: \.id) { query in
                            HStack {
                                Image(systemName: query.icon)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(query.iconAccessibilityLabel)
                                SettingsSearchableText(query.name)
                                Spacer()
                                SettingsSearchableText(query.sourceTypeName)
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(.tertiary)
                                SettingsButton("Test") {
                                    testingQueryId = query.id
                                    Task {
                                        try? await NotificationManagerFactory.makeShared().sendTestQueryReminder(for: query)
                                        try? await Task.sleep(for: .seconds(1))
                                        testingQueryId = nil
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(testingQueryId == query.id)
                            }
                        }
                    }
                } header: {
                    SettingsLabel("Saved Query Reminders", systemImage: "bell.badge")
                } footer: {
                    SettingsSearchableText("These saved queries have reminders enabled. Configure reminder schedules when editing queries.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                .id("watch.reminders")
                .settingsSearchSection("watch.reminders")
            } else if searchScope.anchors.contains("watch.reminders") {
                Section {
                    SettingsSearchableText("No saved queries currently have reminders enabled.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsLabel("Saved Query Reminders", systemImage: "bell.badge")
                }
                .id("watch.reminders")
                .settingsSearchSection("watch.reminders")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            savedQueryStore.reload()
            Task {
                await checkNotificationStatus()
            }
        }
    }

    // MARK: - Helpers

    private var reminderQueries: [SavedQuery] {
        savedQueryStore.savedQueries.filter { $0.reminderEnabled }
    }

    /// The Notifications pane; the app's entry appears there once it has asked for permission at least once
    private func openNotificationSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return }
        }
    }

    private func checkNotificationStatus() async {
        let status = await NotificationManagerFactory.makeShared().checkAuthorizationStatus()
        await MainActor.run {
            switch status {
            case .authorized:
                notificationStatus = "Authorized"
            case .denied:
                notificationStatus = "Denied"
            case .notDetermined:
                notificationStatus = "Not Determined"
            case .provisional:
                notificationStatus = "Provisional"
            case .ephemeral:
                notificationStatus = "Ephemeral"
            @unknown default:
                notificationStatus = "Unknown"
            }
        }

    }
}

#Preview {
    WatchSettingsPane()
}
