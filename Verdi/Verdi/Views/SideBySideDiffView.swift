import SwiftUI

// MARK: - Segment Element for Inline Comments

/// An element in segmented diff display - code, comment, or entry form
private enum SegmentElement: Identifiable {
    case code(DiffSegment)
    case splitCode(SplitDiffSegment)
    case comment(PRRecommendation)
    case externalThread(ReviewConversationThread)
    case commentEntry(line: Int)

    var id: String {
        switch self {
        case .code(let segment): return "segment-\(segment.id)"
        case .splitCode(let segment): return "split-segment-\(segment.id)"
        case .comment(let rec): return "comment-\(rec.id)"
        case .externalThread(let thread): return "external-\(thread.id)"
        case .commentEntry(let line): return "entry-\(line)"
        }
    }
}

/// Side-by-side diff view showing old and new file versions
struct SideBySideDiffView: View {
    /// TextKit repeatedly measures long attributed strings during scroll layout. Keep each text
    /// block bounded on large PRs while preserving line colors, gutters and copy behavior.
    static let maximumCodeLinesPerChunk = 160

    @Environment(\.reviewRepoPath) private var reviewRepoPath
    let file: FileDiff
    @Binding var recommendations: [PRRecommendation]
    let viewMode: DiffViewMode
    var targetLine: Int?
    /// When true, inline comments show checkboxes for selection
    var isSelectable: Bool = false
    /// When true, removes inner ScrollView (for embedding in all-files view)
    var isEmbedded: Bool = false
    /// Store and review let an inline finding start an investigation, as the list does
    var store: ReviewedPRStore?
    var review: ReviewedPR?
    var externalThreads: [ReviewConversationThread] = []
    var externalConversationIsReviewSnapshot = true
    /// Comments posted after the review, marked so they do not read as evidence it saw
    var newExternalCommentIDs: Set<String> = []
    var focusedExternalThreadID: String?
    var investigationFor: (UUID) -> FindingInvestigation? = { _ in nil }
    var progressFor: (UUID) -> InvestigationProgress? = { _ in nil }
    var canResume = false

    /// ViewModel for adding new comments
    @State private var commentViewModel = DiffCommentViewModel()
    /// Threads the reader opened or closed against their default: open threads start expanded,
    /// as on GitHub, and resolved or outdated ones start collapsed
    @State private var toggledExternalThreadIDs: Set<String> = []
    @AppStorage(LayoutOptions.diffToolbarKey) private var diffLayout = DiffToolbarLayout.classic
    /// The finding whose follow-up chat is open
    @State private var chatFinding: PRRecommendation?

    /// Consistent line height for alignment between gutter and content
    private var lineHeight: CGFloat {
        NSFont.monospacedSystemFont(ofSize: AppTypography.pointSize(.body), weight: .regular)
            .boundingRectForFont.height + 4  // Add padding for visual spacing
    }

    // MARK: - Investigation

    /// Investigate needs a saved review and its store; without them the controls stay hidden.
    private func investigateHandler(for rec: PRRecommendation) -> ((Bool) -> Void)? {
        guard let review, let store else { return nil }
        return { resume in
            HeadlessPRReview.investigate(finding: rec, review: review, store: store, resume: resume)
        }
    }

    /// Ask needs a saved review and its store, as Investigate does
    private func askHandler(for rec: PRRecommendation) -> (() -> Void)? {
        guard review != nil, store != nil else { return nil }
        return { chatFinding = rec }
    }

    private func stopInvestigationHandler(for rec: PRRecommendation) -> (() -> Void)? {
        guard let review else { return nil }
        return { HeadlessPRReview.stopInvestigation(finding: rec, review: review) }
    }

    private func externalInvestigationControls(
        for comment: ReviewConversationComment,
        in thread: ReviewConversationThread
    ) -> some View {
        let identity = FindingInvestigation.identity(forExternalCommentID: comment.id)
        let finding = PRRecommendation(file: thread.filePath, line: thread.line,
                                       title: "External review comment", comment: comment.body)
        return ExternalCommentInvestigationControls(
            comment: comment,
            investigation: investigationFor(identity),
            progress: progressFor(identity),
            canResume: canResume,
            onInvestigate: { resume in
                guard let review, let store else { return }
                HeadlessPRReview.investigate(finding: finding, review: review, store: store, resume: resume,
                                             externalComment: comment, externalThread: thread)
            },
            onStop: {
                guard let review else { return }
                HeadlessPRReview.stopInvestigation(externalCommentID: comment.id,
                                                   prNumber: review.prNumber, repoPath: review.repoPath)
            },
            isAvailable: review != nil && store != nil,
            isCompact: diffLayout == .compact
        )
    }

    private func applySuggestion(_ fix: DiffSuggestion, to rec: PRRecommendation) {
        guard let index = recommendations.firstIndex(where: { $0.id == rec.id }) else { return }
        recommendations[index].applySuggestion(fix)
    }

    private func appendToComment(_ addendum: String, of rec: PRRecommendation) {
        guard let index = recommendations.firstIndex(where: { $0.id == rec.id }),
              !recommendations[index].comment.contains(addendum) else { return }
        recommendations[index].comment += addendum
    }

    /// Generate a globally unique line ID (includes file path for embedded mode)
    private func lineId(for lineNum: Int) -> String {
        if isEmbedded {
            return "\(file.displayPath)-line-\(lineNum)"
        } else {
            return "line-\(lineNum)"
        }
    }

    // MARK: - Segmentation Functions

    /// Compute segments for unified view based on comment positions
    private func computeUnifiedSegments(
        lines: [DiffLine],
        comments: [PRRecommendation],
        externalThreads: [ReviewConversationThread],
        addingCommentAtLine: Int?
    ) -> [SegmentElement] {
        // Group comments by line
        var commentsByLine: [Int: [PRRecommendation]] = [:]
        for comment in comments {
            guard let line = comment.line else { continue }
            commentsByLine[line, default: []].append(comment)
        }
        let externalByLine = Dictionary(grouping: externalThreads) { $0.line ?? -1 }

        // Collect break points (lines after which something appears)
        var breakPoints = Set(commentsByLine.keys)
        breakPoints.formUnion(externalByLine.keys)
        if let addingLine = addingCommentAtLine {
            breakPoints.insert(addingLine)
        }

        // Build segments
        var result: [SegmentElement] = []
        var currentLines: [DiffLine] = []

        for line in lines {
            currentLines.append(line)

            if let lineNum = line.newLineNumber, breakPoints.contains(lineNum) {
                // Close current segment
                if !currentLines.isEmpty {
                    result.append(.code(DiffSegment(lines: currentLines)))
                    currentLines = []
                }

                // Add comment entry form if adding here
                if addingCommentAtLine == lineNum {
                    result.append(.commentEntry(line: lineNum))
                }

                // Add comments for this line
                for comment in commentsByLine[lineNum] ?? [] {
                    result.append(.comment(comment))
                }
                for thread in externalByLine[lineNum] ?? [] {
                    result.append(.externalThread(thread))
                }
            }
        }

        // Add remaining lines as final segment
        if !currentLines.isEmpty {
            result.append(.code(DiffSegment(lines: currentLines)))
        }

        return result
    }

    /// Compute segments for split view based on comment positions
    private func computeSplitSegments(
        pairs: [LinePair],
        comments: [PRRecommendation],
        externalThreads: [ReviewConversationThread],
        addingCommentAtLine: Int?
    ) -> [SegmentElement] {
        // Group comments by line (use new line number)
        var commentsByLine: [Int: [PRRecommendation]] = [:]
        for comment in comments {
            guard let line = comment.line else { continue }
            commentsByLine[line, default: []].append(comment)
        }
        let externalByLine = Dictionary(grouping: externalThreads) { $0.line ?? -1 }

        // Collect break points
        var breakPoints = Set(commentsByLine.keys)
        breakPoints.formUnion(externalByLine.keys)
        if let addingLine = addingCommentAtLine {
            breakPoints.insert(addingLine)
        }

        // Build segments
        var result: [SegmentElement] = []
        var currentPairs: [LinePair] = []

        for pair in pairs {
            currentPairs.append(pair)

            // Check if this pair ends at a break point (use new line number)
            let lineNum = pair.new?.newLineNumber ?? pair.old?.oldLineNumber
            if let lineNum = lineNum, breakPoints.contains(lineNum) {
                // Close current segment
                if !currentPairs.isEmpty {
                    result.append(.splitCode(SplitDiffSegment(pairs: currentPairs)))
                    currentPairs = []
                }

                // Add comment entry form if adding here
                if addingCommentAtLine == lineNum {
                    result.append(.commentEntry(line: lineNum))
                }

                // Add comments for this line
                for comment in commentsByLine[lineNum] ?? [] {
                    result.append(.comment(comment))
                }
                for thread in externalByLine[lineNum] ?? [] {
                    result.append(.externalThread(thread))
                }
            }
        }

        // Add remaining pairs as final segment
        if !currentPairs.isEmpty {
            result.append(.splitCode(SplitDiffSegment(pairs: currentPairs)))
        }

        return result
    }

    var body: some View {
        if isEmbedded {
            // Embedded mode: no inner ScrollView, uses parent's ScrollViewReader
            diffContent
                .background(Color.appEditorBackground)
        } else {
            // Standalone mode: has its own ScrollView with line scrolling
            ScrollViewReader { proxy in
                ScrollView {
                    diffContent
                }
                .onChange(of: targetLine) { _, newLine in
                    if let line = newLine {
                        withAnimation {
                            proxy.scrollTo(lineId(for: line), anchor: .center)
                        }
                    }
                }
                .onAppear {
                    // Scroll to target line on initial appearance
                    if let line = targetLine {
                        // Delay slightly to ensure content is rendered
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(100))
                            withAnimation {
                                proxy.scrollTo(lineId(for: line), anchor: .center)
                            }
                        }
                    }
                }
            }
            .background(Color.appEditorBackground)
        }
    }

    @ViewBuilder
    private var diffContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(file.hunks) { hunk in
                hunkView(hunk)
            }
            if !unplacedFindings.isEmpty {
                unplacedFindingsSection
            }
        }
        // One sheet per file section; only the section whose finding asked sets it
        .sheet(item: $chatFinding) { finding in
            if let review, let store { FindingChatSheet(finding: finding, review: review, store: store) }
        }
    }

    /// This file's findings that no hunk line can carry. They are posted in the review body, so
    /// they are listed here rather than dropped from the diff.
    private var unplacedFindings: [PRRecommendation] {
        recommendations.filter { $0.file == file.displayPath && !$0.isPlaceable(in: file) }
    }

    private var unplacedFindingsSection: some View {
        let shownLines = Set(file.hunks.flatMap(\.lines).compactMap(\.newLineNumber))
        return VStack(alignment: .leading, spacing: 8) {
            Label("Findings without a line in this diff", systemImage: "text.badge.xmark")
                .font(AppTypography.font(.caption).weight(.semibold))
                .foregroundStyle(Color.appWarning)
            Text("These post in the review body with the file named, not on a line.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            ForEach(unplacedFindings) { rec in
                VStack(alignment: .leading, spacing: 4) {
                    Text(rec.unplacedReason(in: file) ?? "")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    findingCommentView(rec)
                }
                // Navigation to the reported line lands here when no code row has that id
                .id(rec.line.flatMap { shownLines.contains($0) ? nil : lineId(for: $0) } ?? "unplaced-\(rec.id)")
                .accessibilityIdentifier("diff-unplaced-finding-\(rec.id.uuidString)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appWarning.opacity(0.05))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-unplaced-findings")
    }

    // MARK: - Hunk View

    @ViewBuilder
    private func hunkView(_ hunk: DiffHunk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Hunk header
            hunkHeaderView(hunk)

            // Lines
            if viewMode == .split {
                splitView(hunk)
            } else {
                unifiedView(hunk)
            }
        }
    }

    // MARK: - Hunk Header

    private func hunkHeaderView(_ hunk: DiffHunk) -> some View {
        HStack(spacing: 0) {
            Text(hunk.header)
                .font(AppTypography.font(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            if let context = hunk.contextText {
                Text(context)
                    .font(AppTypography.font(.caption, design: .monospaced))
                    .foregroundStyle(Color.appRepository)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.appPrimary.opacity(0.1))
    }

    // MARK: - Split View (Side by Side)

    private func splitView(_ hunk: DiffHunk) -> some View {
        let pairedLines = pairLinesForSplitView(hunk.lines)

        // Collect all line numbers that have comments in this hunk
        let hunkLineNumbers = Set(hunk.lines.compactMap { $0.newLineNumber })
        let hunkComments = recommendations.filter { rec in
            guard let recLine = rec.line else { return false }
            return hunkLineNumbers.contains(recLine) && rec.isPlaceable(in: file)
        }
        let hunkExternalThreads = externalThreads.filter { thread in
            guard let line = thread.line else { return false }
            return hunkLineNumbers.contains(line)
        }

        let addingLine = commentViewModel.isAddingComment ? commentViewModel.commentTargetLine : nil
        let elements = computeSplitSegments(
            pairs: pairedLines,
            comments: hunkComments,
            externalThreads: hunkExternalThreads,
            addingCommentAtLine: addingLine
        )

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(elements) { element in
                switch element {
                case .splitCode(let segment):
                    let firstLineNum = segment.pairs.first?.new?.newLineNumber ?? segment.pairs.first?.old?.oldLineNumber ?? 0
                    splitCodeSegmentView(segment)
                        .id(lineId(for: firstLineNum))
                case .comment(let rec):
                    splitCommentView(rec)
                        .id(lineId(for: rec.line ?? 0))
                case .externalThread(let thread):
                    externalThreadView(thread, leadingPadding: 60)
                        .id("external-\(thread.id)")
                case .commentEntry(let line):
                    splitCommentEntryView(for: line)
                        .id(lineId(for: line))
                case .code:
                    // Not used in split view
                    EmptyView()
                }
            }
        }
    }

    // MARK: - Split Segment Views

    @ViewBuilder
    private func splitCodeSegmentView(_ segment: SplitDiffSegment) -> some View {
        let markers = gutterMarkers()

        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.chunked(segment.pairs).enumerated()), id: \.offset) { _, pairs in
                HStack(alignment: .top, spacing: 0) {
                    splitSideSegmentView(pairs: pairs, isOldSide: true, markers: markers)

                    Rectangle()
                        .fill(Color.appSeparator)
                        .frame(width: 1)

                    // Comment markers appear on the new side only
                    splitSideSegmentView(pairs: pairs, isOldSide: false, markers: markers)
                }
            }
        }
        .contextMenu {
            Button("Copy Segment") {
                let lines = segment.pairs.compactMap { $0.new ?? $0.old }
                copyLinesToClipboard(lines)
            }
        }
    }

    @ViewBuilder
    private func splitSideSegmentView(
        pairs: [LinePair],
        isOldSide: Bool,
        markers: GutterMarkers
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(pairs.indices, id: \.self) { index in
                    let pair = pairs[index]
                    let line = isOldSide ? pair.old : pair.new
                    HStack(spacing: 2) {
                        Text(lineNumberTextForPair(line, isOldSide: isOldSide))
                            .frame(width: 36, alignment: .trailing)

                        if !isOldSide, let newLine = pair.new {
                            let lineNumber = newLine.newLineNumber
                            commentMarker(
                                for: newLine,
                                hasComments: lineNumber.map(markers.findingLines.contains) ?? false,
                                hasExternalComments: lineNumber.map(markers.externalLines.contains) ?? false,
                                lineHeight: markers.lineHeight
                            )
                        } else {
                            Color.clear.frame(width: 20)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .frame(height: markers.lineHeight)
                    .background(lineNumberBackgroundForPair(line))
                }
            }
            .font(AppTypography.font(.body, design: .monospaced))
            .padding(.trailing, 4)
            .background(Color.appControlBackground.opacity(0.3))

            // Content: Single selectable Text
            DiffCodeText(lines: pairs.map { isOldSide ? $0.old : $0.new })
                .equatable()
        }
    }

    @ViewBuilder
    private func splitCommentView(_ rec: PRRecommendation) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let lineNum = rec.line {
                Text("L\(lineNum)")
                    .font(AppTypography.font(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40)
            }

            InlineCommentView(
                recommendation: rec,
                onToggleApproval: isSelectable ? { approved in
                    if let idx = recommendations.firstIndex(where: { $0.id == rec.id }) {
                        recommendations[idx].isApproved = approved
                    }
                } : nil,
                onUpdateComment: isSelectable ? { newComment in
                    if let idx = recommendations.firstIndex(where: { $0.id == rec.id }) {
                        recommendations[idx].comment = newComment
                    }
                } : nil,
                onDelete: isSelectable ? { reason in
                    recommendations = FindingDeletionHandler.delete(
                        rec,
                        from: recommendations,
                        reason: reason,
                        target: RejectionTarget(repoPath: reviewRepoPath, review: review, reviewStore: store)
                    )
                } : nil,
                alwaysExpanded: true,
                isCompact: diffLayout == .compact,
                investigation: investigationFor(rec.id),
                progress: progressFor(rec.id),
                canResume: canResume,
                onInvestigate: investigateHandler(for: rec),
                onStopInvestigation: stopInvestigationHandler(for: rec),
                onApplySuggestion: { fix in applySuggestion(fix, to: rec) },
                onAppendToComment: { addendum in appendToComment(addendum, of: rec) },
                onAsk: askHandler(for: rec)
            )
        }
        .padding(.leading, 60)
        .padding(.vertical, 4)
        .background(rec.line == targetLine ? Color.appAction.opacity(0.15) : Color.clear)
    }

    @ViewBuilder
    private func splitCommentEntryView(for line: Int) -> some View {
        CommentEntryView(
            viewModel: commentViewModel,
            onSave: { recommendation in
                recommendations.append(recommendation)
                commentViewModel.cancelAddingComment()
            },
            onCancel: {
                commentViewModel.cancelAddingComment()
            }
        )
        .padding(.leading, 60)
        .padding(.vertical, 4)
    }

    /// Build AttributedString for split view (one side)
    private func lineNumberTextForPair(_ line: DiffLine?, isOldSide: Bool) -> String {
        guard let line = line else { return "" }
        let num = isOldSide ? line.oldLineNumber : line.newLineNumber
        return num.map { String($0) } ?? ""
    }

    private func lineNumberBackgroundForPair(_ line: DiffLine?) -> Color {
        guard let line = line else { return .clear }
        switch line.type {
        case .addition: return Color.appSuccess.opacity(0.2)
        case .deletion: return Color.appError.opacity(0.2)
        default: return .clear
        }
    }

    // MARK: - Unified View

    private func unifiedView(_ hunk: DiffHunk) -> some View {
        let hunkLineNumbers = Set(hunk.lines.compactMap(\.newLineNumber))
        let hunkComments = recommendations.filter { rec in
            guard let recLine = rec.line else { return false }
            return hunkLineNumbers.contains(recLine) && rec.isPlaceable(in: file)
        }
        let hunkExternalThreads = externalThreads.filter { thread in
            guard let line = thread.line else { return false }
            return hunkLineNumbers.contains(line)
        }

        let addingLine = commentViewModel.isAddingComment ? commentViewModel.commentTargetLine : nil
        let elements = computeUnifiedSegments(
            lines: hunk.lines,
            comments: hunkComments,
            externalThreads: hunkExternalThreads,
            addingCommentAtLine: addingLine
        )

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(elements) { element in
                switch element {
                case .code(let segment):
                    unifiedCodeSegmentView(segment)
                        .id(lineId(for: segment.lines.first?.newLineNumber ?? 0))
                case .comment(let rec):
                    unifiedCommentView(rec)
                        .id(lineId(for: rec.line ?? 0))
                case .externalThread(let thread):
                    externalThreadView(thread, leadingPadding: 110)
                        .id("external-\(thread.id)")
                case .commentEntry(let line):
                    commentEntryView(for: line)
                        .id(lineId(for: line))
                case .splitCode:
                    // Not used in unified view
                    EmptyView()
                }
            }
        }
    }

    // MARK: - Unified Segment Views

    @ViewBuilder
    private func unifiedCodeSegmentView(_ segment: DiffSegment) -> some View {
        let markers = gutterMarkers()

        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.chunked(segment.lines).enumerated()), id: \.offset) { _, lines in
                unifiedCodeChunkView(lines, markers: markers)
            }
        }
        .contextMenu {
            Button("Copy Segment") {
                copyLinesToClipboard(segment.lines)
            }
        }
    }

    private func unifiedCodeChunkView(_ lines: [DiffLine], markers: GutterMarkers) -> some View {
        let segmentLineHeight = markers.lineHeight
        let codeFont = AppTypography.font(.body, design: .monospaced)
        let commentedLines = markers.findingLines
        let externallyCommentedLines = markers.externalLines

        return HStack(alignment: .top, spacing: 0) {
            // Gutter for this segment
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(lines) { line in
                    let lineNumber = line.newLineNumber
                    HStack(spacing: 2) {
                        Text(line.oldLineNumber.map { String($0) } ?? "")
                            .frame(width: 36, alignment: .trailing)
                        Text(line.newLineNumber.map { String($0) } ?? "")
                            .frame(width: 36, alignment: .trailing)
                        Text(linePrefix(line))
                            .frame(width: 14)
                        commentMarker(
                            for: line,
                            hasComments: lineNumber.map(commentedLines.contains) ?? false,
                            hasExternalComments: lineNumber.map(externallyCommentedLines.contains) ?? false,
                            lineHeight: segmentLineHeight
                        )
                    }
                    .foregroundStyle(.secondary)
                    .frame(height: segmentLineHeight)
                }
            }
            .font(codeFont)
            .padding(.trailing, 4)
            .background(Color.appControlBackground.opacity(0.3))

            // Selectable content for this segment
            DiffCodeText(lines: lines)
                .equatable()
        }
    }

    @ViewBuilder
    private func findingCommentView(_ rec: PRRecommendation) -> some View {
        InlineCommentView(
            recommendation: rec,
            onToggleApproval: isSelectable ? { approved in
                if let idx = recommendations.firstIndex(where: { $0.id == rec.id }) {
                    recommendations[idx].isApproved = approved
                }
            } : nil,
            onUpdateComment: isSelectable ? { newComment in
                if let idx = recommendations.firstIndex(where: { $0.id == rec.id }) {
                    recommendations[idx].comment = newComment
                }
            } : nil,
            onDelete: isSelectable ? { reason in
                recommendations = FindingDeletionHandler.delete(
                    rec,
                    from: recommendations,
                    reason: reason,
                    target: RejectionTarget(repoPath: reviewRepoPath, review: review, reviewStore: store)
                )
            } : nil,
            alwaysExpanded: true,
            isCompact: diffLayout == .compact,
            investigation: investigationFor(rec.id),
            progress: progressFor(rec.id),
            canResume: canResume,
            onInvestigate: investigateHandler(for: rec),
            onStopInvestigation: stopInvestigationHandler(for: rec),
            onApplySuggestion: { fix in applySuggestion(fix, to: rec) },
            onAppendToComment: { addendum in appendToComment(addendum, of: rec) },
            onAsk: askHandler(for: rec)
        )
    }

    private func unifiedCommentView(_ rec: PRRecommendation) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let lineNum = rec.line {
                Text("L\(lineNum)")
                    .font(AppTypography.font(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40)
            }

            findingCommentView(rec)
        }
        .padding(.leading, 110)
        .padding(.vertical, 4)
        .background(rec.line == targetLine ? Color.appAction.opacity(0.15) : Color.clear)
    }

    /// Read-only GitHub discussion. Its cool repository tint and explicit source label keep it
    /// separate from Verdi findings, which use severity styling and review actions.
    private func externalThreadView(_ thread: ReviewConversationThread, leadingPadding: CGFloat) -> some View {
        // The thread a posted finding started repeats the finding's card beside it, so it is
        // named as that and opens only once someone has replied
        let isPostedFinding = thread.postedFinding(savedCommentIds: review?.postedCommentIds,
                                                   findings: recommendations) != nil
        let startsExpanded = !thread.isResolved && !thread.isOutdated
            && !(isPostedFinding && thread.comments.count == 1)
        let isExpanded = focusedExternalThreadID == thread.id
            || startsExpanded != toggledExternalThreadIDs.contains(thread.id)
        let newCount = thread.comments.filter { newExternalCommentIDs.contains($0.id) }.count
        return HStack(alignment: .top, spacing: 8) {
            if let line = thread.line {
                Text("L\(line)")
                    .font(AppTypography.font(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40)
            }

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    if toggledExternalThreadIDs.contains(thread.id) {
                        toggledExternalThreadIDs.remove(thread.id)
                    } else {
                        toggledExternalThreadIDs.insert(thread.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        Image(systemName: "bubble.left.and.text.bubble.right")
                            .foregroundStyle(Color.appRepository)
                        Text(thread.comments.first?.author ?? "GitHub reviewer")
                            .font(AppTypography.font(.caption).weight(.semibold))
                        if thread.comments.first?.authorKind == .bot {
                            AppStatusBadge(label: "Bot", tone: .neutral)
                                .accessibilityIdentifier("diff-external-thread-bot-badge-\(thread.id)")
                        }
                        if thread.comments.count > 1 {
                            AppStatusBadge(label: "\(thread.comments.count) replies", tone: .neutral)
                        }
                        if isPostedFinding {
                            AppStatusBadge(label: "Your posted finding", systemImage: "checkmark.circle.fill",
                                           tone: .success)
                                .help("The comment Verdi posted on GitHub for the finding on this line")
                                .accessibilityIdentifier("diff-external-thread-posted-finding-\(thread.id)")
                            let newReplies = thread.comments.dropFirst()
                                .filter { newExternalCommentIDs.contains($0.id) }.count
                            if newReplies > 0 {
                                AppStatusBadge(label: "\(newReplies) new since review", tone: .action)
                            } else if thread.comments.count == 1 {
                                Text("Same text as the finding. No replies yet.")
                                    .font(.appFinePrint)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else if newCount == thread.comments.count, newCount > 0 {
                            AppStatusBadge(label: "New since review", tone: .action)
                        } else {
                            AppStatusBadge(
                                label: externalConversationIsReviewSnapshot ? "At review time" : "Current GitHub",
                                tone: .neutral
                            )
                            if newCount > 0 {
                                AppStatusBadge(label: "\(newCount) new since review", tone: .action)
                            }
                        }
                        if thread.isResolved { AppStatusBadge(label: "Resolved", tone: .success) }
                        if thread.isOutdated { AppStatusBadge(label: "Outdated", tone: .neutral) }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("diff-external-thread-toggle-\(thread.id)")
                .accessibilityValue("\(thread.isResolved ? "Resolved" : thread.isOutdated ? "Outdated" : "Open"), \(isExpanded ? "Expanded" : "Collapsed")")

                if isExpanded {
                    ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                        if index > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: comment.authorKind == .bot ? "cpu" : "person.circle")
                                    .foregroundStyle(.secondary)
                                Text(comment.author)
                                    .font(AppTypography.font(.caption).weight(.semibold))
                                if comment.authorKind == .bot {
                                    AppStatusBadge(label: "Bot", tone: .neutral)
                                        .accessibilityIdentifier("diff-external-comment-bot-badge-\(comment.id)")
                                }
                                Text.age(since: comment.createdAt)
                                    .font(.appFinePrint)
                                    .foregroundStyle(.secondary)
                                if newExternalCommentIDs.contains(comment.id), newCount < thread.comments.count {
                                    AppStatusBadge(label: "New", tone: .action)
                                }
                                if diffLayout == .compact {
                                    Spacer(minLength: 8)
                                    externalInvestigationControls(for: comment, in: thread)
                                }
                            }
                            MarkdownText(markdown: comment.body, emptyMessage: "No comment text")
                            if diffLayout != .compact {
                                externalInvestigationControls(for: comment, in: thread)
                            }
                        }
                        .accessibilityIdentifier("diff-external-comment-\(comment.id)")
                    }
                }
            }
            .padding(10)
            .background(Color.appRepository.opacity(0.07))
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.appRepository.opacity(0.7)).frame(width: 3)
            }
            .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                    .stroke(focusedExternalThreadID == thread.id ? Color.appAction : Color.appRepository.opacity(0.22),
                            lineWidth: focusedExternalThreadID == thread.id ? 1.5 : AppStroke.hairline)
            }
        }
        .padding(.leading, leadingPadding)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("External GitHub conversation in \(file.displayPath) by \(thread.comments.map(\.author).joined(separator: ", ")) at line \(thread.line ?? 0)")
        .accessibilityIdentifier("diff-external-thread-\(thread.id)")
    }

    @ViewBuilder
    private func commentEntryView(for line: Int) -> some View {
        CommentEntryView(
            viewModel: commentViewModel,
            onSave: { recommendation in
                recommendations.append(recommendation)
                commentViewModel.cancelAddingComment()
            },
            onCancel: {
                commentViewModel.cancelAddingComment()
            }
        )
        .padding(.leading, 110)
        .padding(.vertical, 4)
    }

    /// Copy lines to clipboard
    private func copyLinesToClipboard(_ lines: [DiffLine]) {
        let text = lines.map { linePrefix($0) + $0.content }.joined(separator: "\n")
        copyToClipboard(text)
    }

    // MARK: - Comment Marker

    /// What a segment's gutter needs, computed once per segment rather than once per row
    private struct GutterMarkers {
        let findingLines: Set<Int>
        let externalLines: Set<Int>
        let lineHeight: CGFloat
    }

    private func gutterMarkers() -> GutterMarkers {
        GutterMarkers(
            findingLines: Set(recommendations.compactMap { $0.file == file.displayPath ? $0.line : nil }),
            externalLines: Set(externalThreads.compactMap(\.line)),
            lineHeight: lineHeight
        )
    }

    /// Splits a segment into blocks of at most `maximumCodeLinesPerChunk` rows for TextKit
    nonisolated static func chunked<Element>(_ items: [Element]) -> [[Element]] {
        stride(from: 0, to: items.count, by: maximumCodeLinesPerChunk).map { start in
            Array(items[start..<min(start + maximumCodeLinesPerChunk, items.count)])
        }
    }

    /// Comment marker in the gutter - indicates lines with comments or where comments can be added
    @ViewBuilder
    private func commentMarker(
        for line: DiffLine,
        hasComments: Bool,
        hasExternalComments: Bool,
        lineHeight: CGFloat
    ) -> some View {
        let lineNum = line.newLineNumber
        let canComment = line.type == .addition && lineNum != nil && isSelectable

        Group {
            // Findings in orange and GitHub discussion in purple, as in the file list and file header
            if hasComments && hasExternalComments {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(AppTypography.font(.caption2))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.appWarning, Color.appRepository)
            } else if hasComments {
                // Filled marker - has comments (visual indicator only, comments shown below hunk)
                Image(systemName: "bubble.left.fill")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(Color.appWarning)
            } else if hasExternalComments {
                Image(systemName: "bubble.left.fill")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(Color.appRepository)
            } else if canComment, let lineNum {
                // Empty marker - click to add comment
                Button {
                    commentViewModel.startAddingComment(file: file.displayPath, line: lineNum)
                } label: {
                    Image(systemName: "bubble.left")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary.opacity(0.3))
                }
                .buttonStyle(.plain)
                .opacity(0.5)
                .accessibilityIdentifier("diff-comment-marker-\(file.displayPath)-\(lineNum)")
            } else {
                // Spacer for alignment
                Color.clear.frame(width: 16)
            }
        }
        .frame(width: 20, height: lineHeight)
    }

    // MARK: - Styling Helpers

    private func linePrefix(_ line: DiffLine) -> String {
        switch line.type {
        case .addition: return "+"
        case .deletion: return "-"
        case .context: return " "
        case .header: return "@"
        }
    }

    // MARK: - Line Pairing for Split View

    /// Convert sequential lines into paired old/new for split view
    private func pairLinesForSplitView(_ lines: [DiffLine]) -> [LinePair] {
        var pairs: [LinePair] = []
        var pendingDeletions: [DiffLine] = []
        var pendingAdditions: [DiffLine] = []

        for line in lines {
            switch line.type {
            case .context:
                // Flush pending changes first
                pairs.append(contentsOf: flushPending(&pendingDeletions, &pendingAdditions))
                // Add context line to both sides
                pairs.append(LinePair(old: line, new: line))

            case .deletion:
                pendingDeletions.append(line)

            case .addition:
                pendingAdditions.append(line)

            case .header:
                pairs.append(contentsOf: flushPending(&pendingDeletions, &pendingAdditions))
                pairs.append(LinePair(old: line, new: line))
            }
        }

        // Flush remaining
        pairs.append(contentsOf: flushPending(&pendingDeletions, &pendingAdditions))

        return pairs
    }

    /// Flush pending deletions and additions into paired lines
    private func flushPending(_ deletions: inout [DiffLine], _ additions: inout [DiffLine]) -> [LinePair] {
        var pairs: [LinePair] = []

        // Pair deletions with additions
        let minCount = min(deletions.count, additions.count)
        for i in 0..<minCount {
            pairs.append(LinePair(old: deletions[i], new: additions[i]))
        }

        // Remaining deletions (no matching addition)
        for i in minCount..<deletions.count {
            pairs.append(LinePair(old: deletions[i], new: nil))
        }

        // Remaining additions (no matching deletion)
        for i in minCount..<additions.count {
            pairs.append(LinePair(old: nil, new: additions[i]))
        }

        deletions.removeAll()
        additions.removeAll()

        return pairs
    }

    // MARK: - Clipboard Support

    /// Copy text to the system clipboard
    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Copy all lines in a hunk to the clipboard
    private func copyHunkToClipboard(_ hunk: DiffHunk) {
        let text = hunk.lines.map { linePrefix($0) + $0.content }.joined(separator: "\n")
        copyToClipboard(text)
    }
}
