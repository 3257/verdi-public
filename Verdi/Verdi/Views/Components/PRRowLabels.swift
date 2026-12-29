import SwiftUI

/// The pull request number, the anchor every PR row is scanned by. One size everywhere: the
/// reviewed list, the PR browser, the watcher's queue and its journal.
struct PRNumberLabel: View {
    let number: String

    /// Accepts "123" or "#123"
    init(_ number: String) {
        self.number = number.hasPrefix("#") ? number : "#\(number)"
    }

    var body: some View {
        Text(number)
            .font(AppTypography.font(.headline))
            .fixedSize()
            .accessibilityLabel("Pull request \(number.dropFirst())")
    }
}

/// The repository a row belongs to, in its own colour. `AppStatusBadge` is not used here because
/// a repository is not a status, and its tint comes from `AppPalette.repository`.
struct RepositoryBadge: View {
    let repoPath: String

    /// The last path component, which is the repository's own name
    private var name: String { repoPath.components(separatedBy: "/").last ?? repoPath }

    /// Increased on a selected list row, where the repository colour is unreadable
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Text(name)
            .font(.appFinePrint.weight(.medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(prominence == .increased ? Color.white.opacity(0.22) : Color.appRepository.opacity(0.2))
            .foregroundStyle(prominence == .increased ? Color.white : Color.appRepository)
            .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
            .help(repoPath)
            .accessibilityLabel("Repository \(name)")
    }
}
