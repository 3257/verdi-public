import SwiftUI

/// One chunk of diff code as a single selectable text, coloured per line. Equatable on its lines:
/// the diff re-renders its files on every finding edit or checkbox, and building these strings
/// for every chunk of every open file was most of that work, though the code had not changed.
struct DiffCodeText: View, Equatable {
    /// The chunk's lines in order; nil is the empty side of a split-view pair
    let lines: [DiffLine?]

    var body: some View {
        Text(Self.attributed(lines))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
    }

    static func attributed(_ lines: [DiffLine?]) -> AttributedString {
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            // A space keeps an empty line's height, so the text stays aligned with the gutter
            let content = line?.content ?? ""
            var lineString = AttributedString(content.isEmpty ? " " : content)
            lineString.foregroundColor = switch line?.type {
            case .addition: Color.appSuccess
            case .deletion: Color.appError
            case .context: Color.appText
            case .header: Color.appRepository
            case nil: Color.appText.opacity(0.3)
            }
            result.append(lineString)
            if index < lines.count - 1 { result.append(AttributedString("\n")) }
        }
        result.font = AppTypography.font(.body, design: .monospaced)
        return result
    }
}
