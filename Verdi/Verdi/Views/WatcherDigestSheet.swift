import AppKit
import SwiftUI

/// What the watcher found and did since the last visit
struct WatcherDigestSheet: View {
    let digest: WatcherDigest
    var onOpenReview: (UUID) -> Void
    var onDismiss: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Since your last visit")
                        .font(AppTypography.font(.title2).bold())
                    Text(subtitle)
                        .font(AppTypography.font(.callout))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Mark as seen") {
                    onDismiss()
                    dismiss()
                }
                .accessibilityIdentifier("watcher-digest-mark-seen")
                .keyboardShortcut(.cancelAction)
                .help("Hide these items; the next digest starts from now")
            }
            .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !digest.reviewed.isEmpty {
                        DigestGroup(title: "Reviewed for you", systemImage: "checkmark.seal.fill", tint: Color.appSuccess, events: digest.reviewed) { event in
                            if let reviewId = event.reviewId {
                                Button("Open review") {
                                    onOpenReview(reviewId)
                                    dismiss()
                                }
                                .controlSize(.small)
                            }
                            Button("PR") { NSWorkspace.shared.open(event.prURL) }
                                .controlSize(.small)
                        }
                    }
                    if !digest.needsYou.isEmpty {
                        DigestGroup(title: "Need your review", systemImage: "person.badge.clock", tint: Color.appRepository, events: digest.needsYou) { event in
                            Button("Open PR") { NSWorkspace.shared.open(event.prURL) }
                                .controlSize(.small)
                        }
                    }
                    if !digest.notReady.isEmpty {
                        DigestGroup(title: "Not ready for review yet", systemImage: "exclamationmark.circle", tint: Color.appWarning, events: digest.notReady) { event in
                            Button("Open PR") { NSWorkspace.shared.open(event.prURL) }
                                .controlSize(.small)
                            if let message = event.ownerMessage {
                                Button("Copy note to the author") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(message, forType: .string)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    if !digest.skipped.isEmpty {
                        DigestGroup(title: "Skipped, above the size limit", systemImage: "exclamationmark.triangle", tint: Color.appWarning, events: digest.skipped) { event in
                            Button("Open PR") { NSWorkspace.shared.open(event.prURL) }
                                .controlSize(.small)
                        }
                    }
                    if !digest.failed.isEmpty {
                        DigestGroup(title: "Review failed", systemImage: "xmark.octagon", tint: Color.appError, events: digest.failed) { event in
                            Button("Open PR") { NSWorkspace.shared.open(event.prURL) }
                                .controlSize(.small)
                        }
                    }
                }
                .padding()
            }
        }
        .frame(minWidth: 560, idealWidth: 680, minHeight: 320, idealHeight: 520)
        .accessibilityIdentifier("watcher-digest-sheet")
    }

    private var subtitle: String {
        let what = "\(digest.count) item\(digest.count == 1 ? "" : "s")"
        if let since = digest.since {
            return "\(what) since \(since.formatted(date: .abbreviated, time: .shortened)). The watcher runs while the app is open; this includes the check made at launch."
        }
        return "\(what). The watcher runs while the app is open; this includes the check made at launch."
    }
}

/// One group of events with per-row actions
private struct DigestGroup<Actions: View>: View {
    let title: String
    let systemImage: String
    let tint: Color
    let events: [WatcherEvent]
    @ViewBuilder var actions: (WatcherEvent) -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(title) (\(events.count))", systemImage: systemImage)
                .font(AppTypography.font(.headline))
                .foregroundStyle(tint)
                .accessibilityIdentifier("watcher-digest-group-\(title)")
            ForEach(events) { event in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("#\(event.prNumber) \(event.prTitle)")
                            .font(AppTypography.font(.callout))
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text(event.repoPath.components(separatedBy: "/").last ?? event.repoPath)
                            Text("·")
                            Text.age(since: event.date) + Text(" ago")
                        }
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        // On its own line: beside the date, the reason a PR is not ready was
                        // cut to a few letters by the row's buttons.
                        if let note = event.note, !note.isEmpty {
                            Text(note)
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                    actions(event)
                }
                .padding(8)
                .background(tint.opacity(0.06))
                .clipShape(.rect(cornerRadius: AppCornerRadius.card, style: .continuous))
            }
        }
    }
}
