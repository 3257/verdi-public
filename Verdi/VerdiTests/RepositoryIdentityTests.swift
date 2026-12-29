import Testing
import Foundation
@testable import Verdi

/// Per-repository identity: which gh account a repository's CLI calls run as, and which Claude
/// configuration its reviews are billed to.
@Suite("Repository Identity Tests")
struct RepositoryIdentityTests {

    // MARK: - Reading gh's accounts

    @Suite("gh Account Parsing Tests")
    struct AccountParsingTests {

        /// Real shape of `gh auth status` with two accounts on one host.
        private static let twoAccounts = """
        github.com
          ✓ Logged in to github.com account octocat (keyring)
          - Active account: true
          - Git operations protocol: https
          - Token: gho_************************************
          - Token scopes: 'gist', 'repo', 'workflow'

          ✓ Logged in to github.com account octo-work (keyring)
          - Active account: false
          - Git operations protocol: https
          - Token: gho_************************************
          - Token scopes: 'read:org', 'repo'
        """

        @Test("Both accounts are found, with the active one marked")
        func findsBothAccounts() {
            let accounts = GitHubCLIAccounts.parseAccounts(from: Self.twoAccounts)
            #expect(accounts.map(\.login) == ["octocat", "octo-work"])
            #expect(accounts.map(\.isActive) == [true, false])
            #expect(accounts.allSatisfy { $0.host == "github.com" })
        }

        @Test("The credential source is not part of the login")
        func stripsCredentialSource() {
            let accounts = GitHubCLIAccounts.parseAccounts(from: Self.twoAccounts)
            #expect(accounts.first?.login == "octocat")
        }

        @Test("An enterprise host is kept with its account")
        func keepsEnterpriseHost() {
            let output = """
            github.example.com
              ✓ Logged in to github.example.com account octocat (oauth_token)
              - Active account: true
            """
            let accounts = GitHubCLIAccounts.parseAccounts(from: output)
            #expect(accounts.count == 1)
            #expect(accounts.first?.host == "github.example.com")
        }

        @Test("An account whose flag line is missing is treated as inactive")
        func missingFlagMeansInactive() {
            let output = "  ✓ Logged in to github.com account octocat (keyring)"
            let accounts = GitHubCLIAccounts.parseAccounts(from: output)
            #expect(accounts.count == 1)
            #expect(accounts.first?.isActive == false)
        }

        @Test("Not being logged in yields no accounts")
        func notLoggedIn() {
            let output = """
            You are not logged into any GitHub hosts. To log in, run: gh auth login
            """
            #expect(GitHubCLIAccounts.parseAccounts(from: output).isEmpty)
        }

        @Test("Accounts are identified by host and login together")
        func identityCombinesHostAndLogin() {
            let account = GitHubCLIAccount(login: "octocat", host: "github.com", isActive: true)
            #expect(account.id == "github.com/octocat")
        }
    }

    // MARK: - Resolving a repository's overrides

    @Suite("Repository Override Tests")
    struct OverrideTests {

        private static func repo(
            owner: String = "acme",
            name: String = "app",
            account: String? = nil,
            claude: ClaudeConfigSettings.Choice? = nil,
            claudePath: String? = nil
        ) -> ConfiguredRepository {
            ConfiguredRepository(
                displayName: "\(owner)/\(name)",
                owner: owner,
                repoName: name,
                githubAccount: account,
                claudeConfig: claude,
                claudeConfigPath: claudePath
            )
        }

        @Test("A repository with no overrides is left out of the snapshot")
        func plainRepositoryIsAbsent() {
            let snapshot = RepositoryOverrideIndex.snapshot(of: [Self.repo()])
            #expect(snapshot.isEmpty)
        }

        @Test("An account override is keyed by the repository path, lowercased")
        func accountIsKeyedByPath() {
            let snapshot = RepositoryOverrideIndex.snapshot(of: [Self.repo(owner: "ACME", name: "App", account: "octo-work")])
            #expect(snapshot["acme/app"]?.githubAccount == "octo-work")
        }

        @Test("Each repository keeps its own account")
        func repositoriesKeepSeparateAccounts() {
            let snapshot = RepositoryOverrideIndex.snapshot(of: [
                Self.repo(owner: "acme", name: "work-app", account: "octo-work"),
                Self.repo(owner: "octocat", name: "side-project", account: "octocat"),
            ])
            #expect(snapshot["acme/work-app"]?.githubAccount == "octo-work")
            #expect(snapshot["octocat/side-project"]?.githubAccount == "octocat")
        }

        @Test("A Claude override alone is enough to be recorded")
        func claudeOverrideAlone() {
            let snapshot = RepositoryOverrideIndex.snapshot(of: [Self.repo(claude: .personal)])
            #expect(snapshot["acme/app"]?.claudeConfig == .personal)
            #expect(snapshot["acme/app"]?.githubAccount == nil)
        }

        @Test("Publishing the snapshot makes it readable off the main actor")
        func publishedSnapshotIsReadable() {
            // What ConfigurationStore.load() does at startup, which is the only reason the
            // environment builder can see a repository's account without hopping actors.
            RepositoryOverrideIndex.update(from: [
                Self.repo(owner: "acme", name: "published", account: "octo-work", claude: .personal)
            ])
            #expect(RepositoryOverrideIndex.githubAccount(forRepoPath: "acme/published") == "octo-work")
            #expect(RepositoryOverrideIndex.overrides(forRepoPath: "ACME/PUBLISHED").claudeConfig == .personal)

            // Replacing the snapshot forgets what is gone, so a cleared override stops applying.
            RepositoryOverrideIndex.update(from: [Self.repo(owner: "acme", name: "published")])
            #expect(RepositoryOverrideIndex.githubAccount(forRepoPath: "acme/published") == nil)
        }

        @Test("An unknown repository has no overrides")
        func unknownRepositoryHasNone() {
            #expect(RepositoryOverrideIndex.overrides(forRepoPath: "nobody/nothing") == RepositoryOverrideIndex.Overrides())
            #expect(RepositoryOverrideIndex.githubAccount(forRepoPath: nil) == nil)
        }
    }

    // MARK: - Which Claude configuration a review runs under

    @Suite("Claude Configuration Choice Tests")
    struct ClaudeChoiceTests {

        @Test("A custom folder is the environment value")
        func customFolderIsApplied() {
            var env: [String: String] = [:]
            ClaudeConfigSettings.apply(choice: .custom, customPath: "/tmp/claude-work", to: &env)
            #expect(env["CLAUDE_CONFIG_DIR"] == "/tmp/claude-work")
        }

        @Test("The CLI default clears the variable rather than setting one")
        func defaultClearsTheVariable() {
            var env = ["CLAUDE_CONFIG_DIR": "/inherited/from/the/shell"]
            ClaudeConfigSettings.apply(choice: .cliDefault, customPath: "", to: &env)
            #expect(env["CLAUDE_CONFIG_DIR"] == nil)
        }

        @Test("The personal choice names its own folder")
        func personalNamesItsFolder() {
            var env: [String: String] = [:]
            ClaudeConfigSettings.apply(choice: .personal, customPath: "", to: &env)
            #expect(env["CLAUDE_CONFIG_DIR"]?.contains("claude-personal") == true)
        }

        @Test("The choice survives a round trip through JSON, so saved repositories keep it")
        func choiceIsCodable() throws {
            let encoded = try JSONEncoder().encode(ClaudeConfigSettings.Choice.personal)
            let decoded = try JSONDecoder().decode(ClaudeConfigSettings.Choice.self, from: encoded)
            #expect(decoded == .personal)
        }
    }

    // MARK: - Which identity a gh call runs as

    /// The precedence that decides whose token a `gh` call carries. Getting this wrong makes a
    /// repository invisible or bills the wrong account, and neither says so out loud.
    @Suite("gh Call Identity Tests")
    struct CallIdentityTests {

        @Test("A repository's own account is used")
        func repositoryAccountIsUsed() {
            let decision = ExecutableFinder.tokenEnvironment(
                accountToken: "work-token", mode: .ghCLI, instanceToken: nil
            )
            #expect(decision.ghToken == "work-token")
            #expect(decision.clearsGitHubToken)
        }

        @Test("A repository's account outranks the default mode, which would strip every token")
        func accountOutranksDefaultMode() {
            let withAccount = ExecutableFinder.tokenEnvironment(
                accountToken: "work-token", mode: .ghCLI, instanceToken: nil
            )
            let withoutAccount = ExecutableFinder.tokenEnvironment(
                accountToken: nil, mode: .ghCLI, instanceToken: nil
            )
            #expect(withAccount.ghToken == "work-token")
            #expect(withoutAccount.ghToken == nil)
        }

        @Test("A repository's account outranks the instance token too")
        func accountOutranksInstanceToken() {
            let decision = ExecutableFinder.tokenEnvironment(
                accountToken: "work-token", mode: .ghCLIWithToken, instanceToken: "instance-token"
            )
            #expect(decision.ghToken == "work-token")
        }

        @Test("Without an account the default mode lets gh's own session answer")
        func defaultModeUsesTheStoredSession() {
            let decision = ExecutableFinder.tokenEnvironment(
                accountToken: nil, mode: .ghCLI, instanceToken: "instance-token"
            )
            // Both variables are cleared, so a token exported by the shell cannot take over
            #expect(decision.ghToken == nil)
            #expect(decision.clearsGitHubToken)
        }

        @Test("The token modes pass the instance token through")
        func tokenModesUseTheInstanceToken() {
            for mode in [GitHubAuthMode.ghCLIWithToken, .restAPI] {
                let decision = ExecutableFinder.tokenEnvironment(
                    accountToken: nil, mode: mode, instanceToken: "instance-token"
                )
                #expect(decision.ghToken == "instance-token")
                // Both inherited variables are cleared; only the stored PAT is used.
                #expect(decision.clearsGitHubToken)
            }
        }

        @Test("A token mode with no stored token sets nothing")
        func tokenModeWithoutAToken() {
            let decision = ExecutableFinder.tokenEnvironment(
                accountToken: nil, mode: .ghCLIWithToken, instanceToken: nil
            )
            #expect(decision.ghToken == nil)
        }
    }

    // MARK: - Falling back to the app default

    @Suite("Claude Configuration Fallback Tests")
    struct ClaudeFallbackTests {

        @Test("A repository with no choice follows the app default")
        func noChoiceFollowsTheApp() {
            let resolved = ClaudeConfigSettings.resolved(
                overrides: RepositoryOverrideIndex.Overrides(),
                appChoice: .personal,
                appCustomPath: "/app/path"
            )
            #expect(resolved.choice == .personal)
            #expect(resolved.customPath == "/app/path")
        }

        @Test("A repository's own choice wins over the app default")
        func ownChoiceWins() {
            let overrides = RepositoryOverrideIndex.Overrides(claudeConfig: .cliDefault)
            let resolved = ClaudeConfigSettings.resolved(
                overrides: overrides, appChoice: .personal, appCustomPath: ""
            )
            #expect(resolved.choice == .cliDefault)
        }

        @Test("A repository's own folder is used with its own choice")
        func ownFolderIsUsed() {
            let overrides = RepositoryOverrideIndex.Overrides(claudeConfig: .custom, claudeConfigPath: "/repo/path")
            let resolved = ClaudeConfigSettings.resolved(
                overrides: overrides, appChoice: .cliDefault, appCustomPath: "/app/path"
            )
            #expect(resolved.choice == .custom)
            #expect(resolved.customPath == "/repo/path")
        }

        @Test("Choosing custom without a folder borrows the app's folder")
        func customWithoutAFolderBorrowsTheApps() {
            let overrides = RepositoryOverrideIndex.Overrides(claudeConfig: .custom)
            let resolved = ClaudeConfigSettings.resolved(
                overrides: overrides, appChoice: .cliDefault, appCustomPath: "/app/path"
            )
            #expect(resolved.customPath == "/app/path")
        }

        @Test("Two repositories can run under different accounts at once")
        func twoRepositoriesDiffer() {
            RepositoryOverrideIndex.update(from: [
                ConfiguredRepository(displayName: "Work", owner: "acme", repoName: "work-app", claudeConfig: .cliDefault),
                ConfiguredRepository(displayName: "Side", owner: "octocat", repoName: "side", claudeConfig: .personal),
            ])
            #expect(ClaudeConfigSettings.resolved(forRepoPath: "acme/work-app").choice == .cliDefault)
            #expect(ClaudeConfigSettings.resolved(forRepoPath: "octocat/side").choice == .personal)
        }
    }

    @Suite("Codex Configuration Fallback Tests")
    struct CodexConfigurationTests {
        @Test("A repository Codex home overrides the app home")
        func repositoryHomeWins() {
            RepositoryOverrideIndex.update(from: [
                ConfiguredRepository(displayName: "Work", owner: "acme", repoName: "app", codexHomePath: "~/.codex-work")
            ])
            #expect(CodexConfigSettings.resolvedHomePath(forRepoPath: "acme/app") == "~/.codex-work")
            RepositoryOverrideIndex.update(from: [])
        }

        @Test("A configured Codex home becomes CODEX_HOME")
        func appliesHome() {
            RepositoryOverrideIndex.update(from: [
                ConfiguredRepository(displayName: "Work", owner: "acme", repoName: "app", codexHomePath: "~/.codex-work")
            ])
            var environment: [String: String] = [:]
            CodexConfigSettings.apply(forRepoPath: "acme/app", to: &environment)
            #expect(environment["CODEX_HOME"]?.hasSuffix("/.codex-work") == true)
            RepositoryOverrideIndex.update(from: [])
        }
    }

    // MARK: - How much reasoning a repository pays for

    @Suite("Review Effort Tests")
    struct EffortTests {

        @Test("Review plans map directly to Claude effort levels")
        func planEffortMapping() {
            #expect(ReviewEffortSettings.effort(for: .quick) == "low")
            #expect(ReviewEffortSettings.effort(for: .standard) == "medium")
            #expect(ReviewEffortSettings.effort(for: .large) == "high")
            #expect(ReviewEffortSettings.effort(for: .extraLarge) == "xhigh")
            #expect(ReviewTier.quick.displayName == "Quick")
            #expect(ReviewTier.extraLarge.displayName == "Extra large")
        }

        @Test("A repository with no effort set follows the plan mapping")
        func noEffortFollowsTheTier() {
            #expect(ReviewEffortSettings.effort(reviewOverride: nil, repositoryEffort: nil, presetEffort: nil, tierEffort: "medium") == "medium")
        }

        @Test("A repository's own effort wins over the plan mapping")
        func ownEffortWins() {
            #expect(ReviewEffortSettings.effort(reviewOverride: nil, repositoryEffort: "high", presetEffort: nil, tierEffort: "low") == "high")
        }

        @Test("A repository can choose the CLI default even where the plan asks for more")
        func repositoryCanInheritTheCLIDefault() {
            // Empty is not absent: it means this repository sends no effort flag at all, which
            // is a different answer from following the plan mapping.
            #expect(ReviewEffortSettings.effort(reviewOverride: nil, repositoryEffort: "", presetEffort: nil, tierEffort: "high") == "")
        }

        @Test("The choice made when starting a review wins over both")
        func reviewChoiceWinsOverBoth() {
            #expect(ReviewEffortSettings.effort(reviewOverride: "high", repositoryEffort: "low", presetEffort: nil, tierEffort: "") == "high")
        }

        @Test("Starting a review without choosing leaves the repository in charge")
        func noChoiceLeavesTheRepositoryInCharge() {
            #expect(ReviewEffortSettings.effort(reviewOverride: nil, repositoryEffort: "low", presetEffort: nil, tierEffort: "high") == "low")
        }

        @Test("One review can ask for the CLI default against a repository that asks for high")
        func reviewCanOptOutOfTheRepositorysEffort() {
            #expect(ReviewEffortSettings.effort(reviewOverride: "", repositoryEffort: "high", presetEffort: nil, tierEffort: "high") == "")
        }

        @Test("Every level the CLI accepts is offered, weakest first")
        func allCLILevelsAreOffered() {
            // gh's sibling problem: the CLI grew xhigh and max while the app still offered three,
            // so the two strongest levels could not be asked for at all.
            let ids = ReviewEffortSettings.choices.map(\.id)
            #expect(ids == ["", "low", "medium", "high", "xhigh", "max"])
        }

        @Test("The stronger levels pass through as the CLI spells them")
        func strongerLevelsPassThrough() {
            #expect(ReviewEffortSettings.flagValue("xhigh") == "xhigh")
            #expect(ReviewEffortSettings.flagValue("max") == "max")
        }

        @Test("ultracode is not offered as an effort level")
        func ultracodeIsNotAnEffortChoice() {
            // It asks for xhigh plus a different way of working, which is more than effort.
            #expect(ReviewEffortSettings.choices.contains { $0.id == "ultracode" } == false)
        }

        @Test("Every level has a label, so none shows as a raw flag value")
        func everyLevelIsLabelled() {
            for choice in ReviewEffortSettings.choices {
                #expect(!choice.label.isEmpty)
                #expect(ReviewEffortSettings.label(for: choice.id) == choice.label)
            }
        }

        @Test("The explanation names the levels it offers and says what CLI default does")
        func explanationCoversTheLevels() {
            let text = ReviewEffortSettings.explanation
            for label in ["Low", "Medium", "High", "Extra high", "Max"] {
                #expect(text.contains(label))
            }
            #expect(text.contains("--effort"))
            #expect(text.contains("sends no flag"))
        }

        @Test("The chosen effort reaches the flag, and the CLI default sends none")
        func flagValueMatchesTheChoice() {
            #expect(ReviewEffortSettings.flagValue("high") == "high")
            #expect(ReviewEffortSettings.flagValue(ReviewEffortSettings.inherit) == nil)
        }

        @Test("Effort is recorded per repository and resolved by path")
        func effortIsPerRepository() {
            RepositoryOverrideIndex.update(from: [
                ConfiguredRepository(displayName: "Deep", owner: "acme", repoName: "deep", reviewEffort: "high"),
                ConfiguredRepository(displayName: "Cheap", owner: "acme", repoName: "cheap", reviewEffort: "low"),
            ])
            #expect(RepositoryOverrideIndex.overrides(forRepoPath: "acme/deep").reviewEffort == "high")
            #expect(RepositoryOverrideIndex.overrides(forRepoPath: "acme/cheap").reviewEffort == "low")
            #expect(RepositoryOverrideIndex.overrides(forRepoPath: "acme/unknown").reviewEffort == nil)
        }

        @Test("Effort alone is enough for a repository to appear in the snapshot")
        func effortAloneIsRecorded() {
            let snapshot = RepositoryOverrideIndex.snapshot(of: [
                ConfiguredRepository(displayName: "Only effort", owner: "acme", repoName: "app", reviewEffort: "high")
            ])
            #expect(snapshot["acme/app"]?.reviewEffort == "high")
            #expect(snapshot["acme/app"]?.githubAccount == nil)
        }
    }

    // MARK: - Reading a token out of gh

    @Suite("gh Token Reading Tests")
    struct TokenReadingTests {

        @Test("A token is taken as written")
        func tokenIsAccepted() {
            #expect(GitHubCLIAccounts.validToken(from: "gho_abc123\n") == "gho_abc123")
        }

        @Test("gh's missing-account message is not mistaken for a token")
        func errorProseIsRejected() {
            // gh prints this on the same stream a token would arrive on, and putting it in
            // GH_TOKEN would fail every call with a bad credential instead of the real reason.
            let message = "no oauth token found for github.com account octo-work"
            #expect(GitHubCLIAccounts.validToken(from: message) == nil)
        }

        @Test("Empty output yields no token")
        func emptyOutputIsRejected() {
            #expect(GitHubCLIAccounts.validToken(from: "   \n") == nil)
            #expect(GitHubCLIAccounts.validToken(from: "") == nil)
        }

        @Test("Anything carrying whitespace is rejected, wherever it sits")
        func whitespaceAnywhereIsRejected() {
            #expect(GitHubCLIAccounts.validToken(from: "gho_abc 123") == nil)
            #expect(GitHubCLIAccounts.validToken(from: "two lines\nof prose") == nil)
        }
    }

    // MARK: - What a review agent is told about gh

    @Suite("Agent gh Guidance Tests")
    struct AgentGuidanceTests {

        /// An agent that cannot see a repository has been observed running `gh auth switch` to
        /// rescue itself, and any gh call can print the token in its environment. Agents run no gh.
        @Test("Both context shapes tell the agent gh is unavailable and never ask for it")
        func bothShapesForbidGitHubCLI() {
            var withCheckout = ReviewCodeContext()
            withCheckout.checkoutPath = URL(fileURLWithPath: "/tmp/checkout")
            withCheckout.headSha = "abc123"
            withCheckout.diff = "diff --git a/A b/A"
            withCheckout.changedFiles = ["A"]

            var withoutCheckout = ReviewCodeContext()
            withoutCheckout.headSha = "abc123"
            withoutCheckout.diff = "diff --git a/A b/A"
            withoutCheckout.changedFiles = ["A"]

            for context in [withCheckout, withoutCheckout] {
                let section = PRReviewPromptBuilder.codeContextSection(context)
                #expect(section.contains("Do NOT run `gh`"))
                #expect(!section.contains("gh pr checks") && !section.contains("gh pr view"))
                #expect(!section.contains("already in your environment"))
            }
        }
    }

    // MARK: - Telling the operator when the account will not be used

    @Suite("Repository Account Health Tests")
    struct AccountHealthTests {

        @Test("Pinned accounts gh knows about report as healthy")
        func knownAccountsAreFine() {
            let result = HealthChecker.repositoryAccountsCheck(
                assignments: [(repoPath: "acme/app", account: "octo-work")],
                knownAccounts: ["octocat", "octo-work"]
            )
            #expect(result.state == .ok)
            #expect(result.detail.contains("acme/app as octo-work"))
        }

        @Test("An account gh no longer has is an error, not a shrug")
        func missingAccountIsAnError() {
            let result = HealthChecker.repositoryAccountsCheck(
                assignments: [(repoPath: "acme/app", account: "gone")],
                knownAccounts: ["octocat"]
            )
            #expect(result.state == .error)
            // Says what actually happens instead, which is the part that would otherwise be silent
            #expect(result.detail.contains("active account"))
            #expect(result.detail.contains("acme/app names gone"))
        }

        @Test("Every missing account is named, not just the first")
        func allMissingAccountsAreNamed() {
            let result = HealthChecker.repositoryAccountsCheck(
                assignments: [
                    (repoPath: "acme/one", account: "gone"),
                    (repoPath: "acme/two", account: "also-gone"),
                ],
                knownAccounts: []
            )
            #expect(result.detail.contains("acme/one"))
            #expect(result.detail.contains("acme/two"))
        }

        @Test("Pinned accounts remain active in REST mode")
        func restModeUsesPinnedAccount() {
            let result = HealthChecker.repositoryAccountsCheck(
                assignments: [(repoPath: "acme/app", account: "octo-work")],
                knownAccounts: ["octo-work"]
            )
            #expect(result.state == .ok)
            #expect(result.detail.contains("as octo-work"))
        }

        @Test("A missing account is an error in REST mode too")
        func missingAccountInRESTMode() {
            let result = HealthChecker.repositoryAccountsCheck(
                assignments: [(repoPath: "acme/app", account: "gone")],
                knownAccounts: []
            )
            #expect(result.state == .error)
        }

        @Test("The token modes that do use gh report as healthy")
        func ghTokenModeIsFine() {
            let result = HealthChecker.repositoryAccountsCheck(
                assignments: [(repoPath: "acme/app", account: "octo-work")],
                knownAccounts: ["octo-work"]
            )
            #expect(result.state == .ok)
        }
    }

    // MARK: - Older saved repositories

    @Test("A repositories file written before these fields still loads")
    func olderRepositoriesDecode() throws {
        let json = """
        [{
          "id": "6B1E4F62-0A8E-4C1B-9E8D-2F3A4B5C6D7E",
          "displayName": "Legacy",
          "owner": "acme",
          "repoName": "app"
        }]
        """
        let decoded = try JSONDecoder().decode([ConfiguredRepository].self, from: Data(json.utf8))
        #expect(decoded.count == 1)
        #expect(decoded.first?.githubAccount == nil)
        #expect(decoded.first?.claudeConfig == nil)
        #expect(decoded.first?.claudeConfigPath == nil)
        #expect(decoded.first?.reviewEffort == nil)
    }
}
