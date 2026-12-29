import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

/// Review sheets hosted in-process and compared with saved images
@Suite("Review sheets, hosted")
@MainActor
struct SheetsHostedTests {
    @Test("The post sheet previews the written review before posting", arguments: [ColorScheme.light, .dark])
    func postConfirmation(_ scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let sheet = PostSelectedReviewSheet(
            findingCount: 2,
            scope: "across the diff",
            reviewContent: Self.reviewContent,
            canApprove: true,
            onPost: { _, _ in }
        )
        let window = HostedWindow(NSHostingView(rootView: sheet.hostedForSnapshot(scheme)),
                                  size: CGSize(width: 700, height: 600), scheme: scheme)
        try ViewSnapshot.expectMatch("post-sheet-\(scheme)", window.render())
    }

    private static let reviewContent = """
    # Review: PR #9

    ## Summary
    Review complete. The change is well guarded and I found no high-severity defects.

    ### What I verified
    - **Gating is in place.** The new branch runs only when the flag is on.
    - **Fallback keeps working.** The old loader still serves other regions.
    """
}
