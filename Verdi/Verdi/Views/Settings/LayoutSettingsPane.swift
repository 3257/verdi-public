import SwiftUI

/// Settings → Layout: each alternative layout beside the classic one, shown as a rough picture.
/// Clicking a picture switches to that layout at once; the classic one stays the default.
struct LayoutSettingsPane: View {
    @AppStorage(LayoutOptions.windowKey) private var window = WindowLayout.threeColumns
    @AppStorage(LayoutOptions.reviewScreenKey) private var reviewScreen = ReviewScreenLayout.classic
    @AppStorage(LayoutOptions.findingsKey) private var findings = FindingsPresentation.list
    @AppStorage(LayoutOptions.diffToolbarKey) private var diffToolbar = DiffToolbarLayout.classic
    @AppStorage(LayoutOptions.commandPaletteKey) private var commandPalette = false
    @AppStorage(LayoutOptions.findingActionsKey) private var findingActions = FindingActionsLayout.classic
    @AppStorage(LayoutOptions.reviewHeaderKey) private var reviewHeader = ReviewHeaderLayout.classic

    var body: some View {
        Form {
            Section {
                LayoutChoiceRow {
                    LayoutChoiceCard(isSelected: window == .threeColumns, identifier: "layout-window-three") {
                        window = .threeColumns
                    } preview: { WireThreeColumns() } title: {
                        SettingsSearchableText("Three columns")
                    } caption: {
                        SettingsSearchableText("Sidebar, list of PRs and the review.")
                    }
                    LayoutChoiceCard(isSelected: window == .twoColumns, identifier: "layout-window-two") {
                        window = .twoColumns
                    } preview: { WireTwoColumns() } title: {
                        SettingsSearchableText("Two columns")
                    } caption: {
                        SettingsSearchableText("No sidebar. A menu over the list reaches every query and review list, so the review gets the width.")
                    }
                }
            } header: {
                SettingsLabel("Main window", systemImage: "rectangle.split.3x1")
            }
            .id("layout.window")
            .settingsSearchSection("layout.window")

            Section {
                LayoutChoiceRow {
                    LayoutChoiceCard(isSelected: reviewScreen == .classic, identifier: "layout-review-classic") {
                        reviewScreen = .classic
                    } preview: { WireReviewClassic() } title: {
                        SettingsSearchableText("Classic")
                    } caption: {
                        SettingsSearchableText("Severity and posted chips; every finding shows its whole comment and nearby discussion.")
                    }
                    LayoutChoiceCard(isSelected: reviewScreen == .tidy, identifier: "layout-review-tidy") {
                        reviewScreen = .tidy
                    } preview: { WireReviewTidy() } title: {
                        SettingsSearchableText("Tidy")
                    } caption: {
                        SettingsSearchableText("To post, Posted or All and a Severity menu. A finding takes two lines until you move to it.")
                    }
                }
            } header: {
                SettingsLabel("Review screen", systemImage: "list.bullet.rectangle")
            }
            .id("layout.review")
            .settingsSearchSection("layout.review")

            Section {
                VStack(alignment: .leading, spacing: 0) {
                    LayoutChoiceRow {
                        LayoutChoiceCard(isSelected: reviewHeader == .classic,
                                         identifier: "layout-review-header-classic") {
                            reviewHeader = .classic
                        } preview: { WireReviewHeaderClassic() } title: {
                            SettingsSearchableText("Classic")
                        } caption: {
                            SettingsSearchableText("Icons for Open PR, Terminal, Review changes and Re-review.")
                        }
                        LayoutChoiceCard(isSelected: reviewHeader == .grouped,
                                         identifier: "layout-review-header-grouped") {
                            reviewHeader = .grouped
                        } preview: { WireReviewHeaderGrouped() } title: {
                            SettingsSearchableText("Grouped")
                        } caption: {
                            SettingsSearchableText("The same buttons in groups; the two that cost money are named.")
                        }
                    }
                    LayoutChoiceRow {
                        LayoutChoiceCard(isSelected: reviewHeader == .merged,
                                         identifier: "layout-review-header-merged") {
                            reviewHeader = .merged
                        } preview: { WireReviewHeaderMerged() } title: {
                            SettingsSearchableText("Review again")
                        } caption: {
                            SettingsSearchableText("Terminal, Review again and Open Diff. The PR number opens GitHub.")
                        }
                        LayoutChoiceCard(isSelected: reviewHeader == .menu,
                                         identifier: "layout-review-header-menu") {
                            reviewHeader = .menu
                        } preview: { WireReviewHeaderMenu() } title: {
                            SettingsSearchableText("Actions menu")
                        } caption: {
                            SettingsSearchableText("One Actions menu beside Open Diff. The PR number opens GitHub.")
                        }
                    }
                }
            } header: {
                SettingsLabel("Review header", systemImage: "rectangle.topthird.inset.filled")
            }
            .id("layout.review-header")
            .settingsSearchSection("layout.review-header")

            Section {
                LayoutChoiceRow {
                    LayoutChoiceCard(isSelected: findings == .list, identifier: "layout-findings-list") {
                        findings = .list
                    } preview: { WireFindingsList() } title: {
                        SettingsSearchableText("List")
                    } caption: {
                        SettingsSearchableText("Every finding in one list; select the ones to post.")
                    }
                    LayoutChoiceCard(isSelected: findings == .deck, identifier: "layout-findings-deck") {
                        findings = .deck
                    } preview: { WireFindingsDeck() } title: {
                        SettingsSearchableText("Triage deck")
                    } caption: {
                        SettingsSearchableText("One finding at a time. Space keeps it, X skips it, E edits, I investigates.")
                    }
                }
            } header: {
                SettingsLabel("Findings", systemImage: "rectangle.stack")
            }
            .id("layout.findings")
            .settingsSearchSection("layout.findings")

            Section {
                VStack(alignment: .leading, spacing: 0) {
                    LayoutChoiceRow {
                        LayoutChoiceCard(isSelected: findingActions == .classic,
                                         identifier: "layout-finding-actions-classic") {
                            findingActions = .classic
                        } preview: { WireFindingActionsClassic() } title: {
                            SettingsSearchableText("Classic")
                        } caption: {
                            SettingsSearchableText("Icons on the finding in the list, key buttons under the deck card, labelled buttons in the diff.")
                        }
                        LayoutChoiceCard(isSelected: findingActions == .bar, identifier: "layout-finding-actions-bar") {
                            findingActions = .bar
                        } preview: { WireFindingActionsBar() } title: {
                            SettingsSearchableText("One bar")
                        } caption: {
                            SettingsSearchableText("The same labelled bar under the finding everywhere: Investigate, Ask, Edit, Delete. Nothing hides behind hover.")
                        }
                    }
                    LayoutChoiceRow {
                        LayoutChoiceCard(isSelected: findingActions == .strip,
                                         identifier: "layout-finding-actions-strip") {
                            findingActions = .strip
                        } preview: { WireFindingActionsStrip() } title: {
                            SettingsSearchableText("Card strip")
                        } caption: {
                            SettingsSearchableText("One icon strip on the finding's title line everywhere. The deck's bar keeps only Skip, Keep and moving.")
                        }
                        LayoutChoiceCard(isSelected: findingActions == .agentMenu,
                                         identifier: "layout-finding-actions-menu") {
                            findingActions = .agentMenu
                        } preview: { WireFindingActionsMenu() } title: {
                            SettingsSearchableText("Agent menu")
                        } caption: {
                            SettingsSearchableText("Investigate, Resume reviewer and Ask in one Agent menu that says what each costs; Edit and Delete as icons.")
                        }
                    }
                }
            } header: {
                SettingsLabel("Finding actions", systemImage: "hand.tap")
            }
            .id("layout.finding-actions")
            .settingsSearchSection("layout.finding-actions")

            Section {
                LayoutChoiceRow {
                    LayoutChoiceCard(isSelected: diffToolbar == .classic, identifier: "layout-diff-classic") {
                        diffToolbar = .classic
                    } preview: { WireDiffClassic() } title: {
                        SettingsSearchableText("Classic")
                    } caption: {
                        SettingsSearchableText("Split or Unified and Diff or Since review as segmented controls; tall finding cards.")
                    }
                    LayoutChoiceCard(isSelected: diffToolbar == .compact, identifier: "layout-diff-compact") {
                        diffToolbar = .compact
                    } preview: { WireDiffCompact() } title: {
                        SettingsSearchableText("Compact")
                    } caption: {
                        SettingsSearchableText("One View menu for both choices and GitHub comments; finding actions on the title line.")
                    }
                }
            } header: {
                SettingsLabel("Diff window", systemImage: "rectangle.split.2x1")
            }
            .id("layout.diff")
            .settingsSearchSection("layout.diff")

            Section {
                LayoutChoiceRow {
                    LayoutChoiceCard(isSelected: !commandPalette, identifier: "layout-quick-actions-off") {
                        commandPalette = false
                    } preview: { WireQuickActionsOff() } title: {
                        SettingsSearchableText("Off")
                    } caption: {
                        SettingsSearchableText("Actions stay in their buttons and menus.")
                    }
                    LayoutChoiceCard(isSelected: commandPalette, identifier: "layout-quick-actions-on") {
                        commandPalette = true
                    } preview: { WireQuickActionsOn() } title: {
                        SettingsSearchableText("On")
                    } caption: {
                        SettingsSearchableText("⌘K opens a search box: run a review action, go to a list or open a reviewed PR.")
                    }
                }
            } header: {
                SettingsLabel("Quick actions (⌘K)", systemImage: "command")
            } footer: {
                SettingsSearchableText("Each layout keeps every action. Click a picture to switch; Classic is the original.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("layout.quick-actions")
            .settingsSearchSection("layout.quick-actions")
        }
        .formStyle(.grouped)
    }
}

/// Two choices side by side, or stacked when the pane is narrow
private struct LayoutChoiceRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { content }
            VStack(alignment: .leading, spacing: 12) { content }
        }
        .padding(.vertical, 4)
    }
}

/// One layout: its picture, its name and what changes. The whole card is the button.
private struct LayoutChoiceCard<Preview: View, Title: View, Caption: View>: View {
    let isSelected: Bool
    let identifier: String
    let action: () -> Void
    @ViewBuilder var preview: Preview
    @ViewBuilder var title: Title
    /// What changes with this layout, in a line or two
    @ViewBuilder var caption: Caption

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                preview
                    .frame(maxWidth: .infinity)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.appAction : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        title
                            .font(AppTypography.font(.headline))
                        caption
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
            .frame(width: 260, alignment: .topLeading)
            .contentShape(.rect)
            .background(isSelected ? Color.appAction.opacity(0.08) : Color.clear,
                        in: .rect(cornerRadius: AppCornerRadius.card))
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.card)
                    .stroke(isSelected ? Color.appAction : Color.secondary.opacity(0.25),
                            lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(identifier)
    }
}
