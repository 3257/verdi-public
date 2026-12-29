import SwiftUI

/// Where a finding will post, when that is not simply "on its line": Verdi moved its line, could
/// not confirm it, or the diff cannot carry it. A checked line that posts in place shows nothing.
struct FindingLineBadge: View {
    let recommendation: PRRecommendation
    /// Why the diff cannot carry the finding; nil when it can, or when the diff is not loaded
    var offDiffReason: String?

    var body: some View {
        if let content {
            AppStatusBadge(label: content.label, systemImage: content.icon, tone: content.tone)
                .help(content.help)
                .accessibilityIdentifier("finding-line-badge-\(recommendation.id.uuidString)")
        }
    }

    private var content: (label: String, icon: String, tone: AppStatusTone, help: String)? {
        let correction = recommendation.lineCheck == .corrected
            ? "The reviewer reported this\(recommendation.reportedLine.map { " at line \($0)" } ?? ""); "
                + "the code it quotes is on line \(recommendation.line.map(String.init) ?? "?"). "
            : ""
        if recommendation.lineCheck == .unconfirmed {
            return ("Line not found", "questionmark.text.page", .warning,
                    "The code this finding quotes is not in the file at the reviewed commit, so its line "
                        + "cannot be trusted. It posts in the review body with the file named.")
        }
        if let offDiffReason {
            return ("Not on the diff", "text.badge.xmark", .warning,
                    correction + offDiffReason + " It posts in the review body with the file named.")
        }
        switch recommendation.lineCheck {
        case .corrected:
            return ("Line corrected", "arrow.up.and.down.text.horizontal", .neutral, correction)
        case .noAnchor:
            return ("Line unchecked", "text.magnifyingglass", .neutral,
                    "The reviewer quoted no code for this line, so Verdi could not check it.")
        case .verified, .unconfirmed, nil:
            return nil
        }
    }
}
