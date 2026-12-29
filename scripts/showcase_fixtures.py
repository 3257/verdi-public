"""Realistic demo content for the `showcase` fixture scenario.

The regression scenarios use obviously synthetic data (`fixture/repo-a`, `fixtureValue1 = 1`),
which is right for tests and wrong for a README screenshot or a walkthrough video. This module
holds an invented team, its repositories, pull requests, code and review findings. Every name
here is made up: no real company, person, repository or code base is described.

`generate_fixtures.py --scenario showcase` installs this content into the generator's hooks and
then writes the same file layout as `ui-smoke`, so the fixture app loads it unchanged.
"""

REPOS = ["harborline/ios-app", "harborline/payments-kit"]
DISPLAY_NAMES = {"harborline/ios-app": "Harborline iOS", "harborline/payments-kit": "Payments Kit"}

AUTHORS = ["maya-okafor", "tomas-lind", "priya-raman", "jonas-weber", "elena-marchetti",
           "samir-haddad", "ingrid-solberg", "daniel-kovacs"]
REVIEWERS = ["priya-raman", "jonas-weber", "maya-okafor", "tomas-lind", "elena-marchetti"]


def story(title, branch, summary, files, findings, threads, body):
    return {"title": title, "branch": branch, "summary": summary, "files": files,
            "findings": findings, "threads": threads, "body": body}


def finding(path, line, kind, severity, confidence, title, comment):
    return {"file": path, "line": line, "type": kind, "severity": severity,
            "confidence": confidence, "title": title, "comment": comment}


TOKEN_REFRESH = story(
    "Retry token refresh once before signing the user out",
    "fix/token-refresh-retry",
    "The session refresher now retries a failed refresh once before it signs the user out. "
    "The retry itself is sound; two paths around it are not.",
    {
        "Sources/Session/TokenRefresher.swift": (18, [
            " actor TokenRefresher {",
            "     private let client: AuthClient",
            "     private let store: CredentialStore",
            "+    private var inFlight: Task<AccessToken, Error>?",
            " ",
            "     func validToken() async throws -> AccessToken {",
            "         if let token = store.accessToken, !token.isExpired {",
            "             return token",
            "         }",
            "-        return try await refresh()",
            "+        return try await refreshWithRetry()",
            "     }",
            " ",
            "+    private func refreshWithRetry() async throws -> AccessToken {",
            "+        do {",
            "+            return try await refresh()",
            "+        } catch {",
            "+            try await Task.sleep(for: .milliseconds(400))",
            "+            return try await refresh()",
            "+        }",
            "+    }",
            "+",
            "     private func refresh() async throws -> AccessToken {",
            "-        let response = try await client.refresh(using: store.refreshToken)",
            "+        let response = try await client.refresh(using: store.refreshToken!)",
            "         store.accessToken = response.accessToken",
            "+        print(\"refreshed token \\(response.accessToken.value)\")",
            "         return response.accessToken",
            "     }",
            " }",
        ]),
        "Sources/Session/SessionGate.swift": (41, [
            "     func handle(_ error: Error) async {",
            "-        if error is AuthError {",
            "-            await signOut()",
            "-        }",
            "+        guard let authError = error as? AuthError else { return }",
            "+        if authError == .refreshRejected {",
            "+            await signOut()",
            "+        }",
            "     }",
        ]),
    },
    [
        finding("Sources/Session/TokenRefresher.swift", "store.refreshToken!", "bug", "critical", "high",
                "Force unwrap crashes when no refresh token is stored",
                "`store.refreshToken!` traps for a user who was signed out in another window, or whose "
                "Keychain item was removed. Before this change the optional went to the client, which "
                "returned `AuthError.missingToken`. Unwrap with `guard let` and throw that error."),
        finding("Sources/Session/TokenRefresher.swift", "print(", "security", "critical", "high",
                "Access token is written to the console",
                "The `print` call writes the full access token to the unified log, where any process "
                "of the same user can read it. Remove the line, or log only that a refresh happened."),
        finding("Sources/Session/TokenRefresher.swift", "} catch {", "bug", "warning", "medium",
                "The retry also runs for a rejected refresh token",
                "The `catch` retries every error. When the server rejects the refresh token, the second "
                "call cannot succeed and only delays sign-out by 400 ms. Retry on transport errors "
                "only, and rethrow `AuthError.refreshRejected` at once."),
        finding("Sources/Session/TokenRefresher.swift", 21, "bug", "suggestion", "medium",
                "`inFlight` is declared and never used",
                "Two callers that arrive together still start two refreshes. Store the task in "
                "`inFlight` and await it from the second caller, or remove the property."),
    ],
    [
        ("inline", "Sources/Session/TokenRefresher.swift", "} catch {", "priya-raman", "person", False,
         "Should the retry apply to a 401 from the refresh endpoint? That one will not recover."),
        ("inline", "Sources/Session/SessionGate.swift", ".refreshRejected", "harborline-ci[bot]", "bot", False,
         "Coverage for `SessionGate.handle(_:)` dropped from 92% to 71% in this change."),
        ("inline", "Sources/Session/TokenRefresher.swift", 21, "jonas-weber", "person", True,
         "Is `inFlight` meant for a follow-up? It has no reader yet."),
        ("general", None, None, "maya-okafor", "person", False,
         "Tested on a flaky hotspot: the sign-outs we saw in TestFlight no longer happen."),
        ("general", None, None, "harborline-ci[bot]", "bot", False,
         "Build 4182 passed: unit tests, snapshot tests, SwiftLint."),
        ("general", None, None, "elena-marchetti", "person", False,
         "Support has 14 tickets on surprise sign-outs this month, so this is worth a point release."),
    ],
    "A dropped connection during token refresh signed the user out. This retries the refresh once "
    "before giving up.\n\n## Changes\n- `TokenRefresher` retries a failed refresh after 400 ms\n"
    "- `SessionGate` signs out only when the refresh token is rejected",
)

BALANCE_CACHE = story(
    "Cache account balances for offline launch",
    "feature/offline-balances",
    "Balances are now cached on disk and shown at launch while the network request runs. "
    "The cache has no expiry and is not cleared at sign-out.",
    {
        "Sources/Accounts/BalanceCache.swift": (1, [
            "+import Foundation",
            "+",
            "+struct CachedBalance: Codable {",
            "+    let accountID: String",
            "+    let amount: Decimal",
            "+    let currency: String",
            "+    let fetchedAt: Date",
            "+}",
            "+",
            "+final class BalanceCache {",
            "+    private let url = URL.documentsDirectory.appending(path: \"balances.json\")",
            "+",
            "+    func load() -> [CachedBalance] {",
            "+        guard let data = try? Data(contentsOf: url) else { return [] }",
            "+        return (try? JSONDecoder().decode([CachedBalance].self, from: data)) ?? []",
            "+    }",
            "+",
            "+    func save(_ balances: [CachedBalance]) {",
            "+        let data = try! JSONEncoder().encode(balances)",
            "+        try? data.write(to: url)",
            "+    }",
            "+}",
        ]),
        "Sources/Accounts/AccountsViewModel.swift": (27, [
            "     func load() async {",
            "+        balances = cache.load().map(Balance.init)",
            "         do {",
            "             let fresh = try await service.fetchBalances()",
            "             balances = fresh",
            "+            cache.save(fresh.map(CachedBalance.init))",
            "         } catch {",
            "-            state = .failed(error)",
            "+            state = balances.isEmpty ? .failed(error) : .stale",
            "         }",
            "     }",
        ]),
    },
    [
        finding("Sources/Accounts/BalanceCache.swift", 11, "security", "critical", "high",
                "Balances are stored unprotected in Documents",
                "`balances.json` sits in the Documents directory with the default protection class, "
                "is included in backups, and is visible in the Files app when file sharing is on. "
                "Write it to Application Support with `.completeFileProtection`, and exclude it from backup."),
        finding("Sources/Accounts/BalanceCache.swift", 18, "bug", "warning", "high",
                "The cache outlives the session",
                "Nothing removes the file at sign-out, so the next user of the device sees the previous "
                "user's balances until the first fetch returns. Clear the cache in `SessionGate.signOut()`."),
        finding("Sources/Accounts/AccountsViewModel.swift", 34, "bug", "warning", "medium",
                "Stale balances have no age",
                "`.stale` shows cached amounts, but `fetchedAt` is never read. A balance from last week "
                "looks the same as one from a minute ago. Show the age, and drop entries older than a day."),
        finding("Sources/Accounts/BalanceCache.swift", 19, "errorHandling", "suggestion", "medium",
                "`try!` on encoding",
                "Encoding these values cannot fail today, but a `try!` in a save path turns a future "
                "model change into a crash at launch. Use `try?` as `load()` does."),
    ],
    [
        ("inline", "Sources/Accounts/BalanceCache.swift", 11, "tomas-lind", "person", False,
         "Documents is user-visible. Did security sign off on storing balances there?"),
        ("inline", "Sources/Accounts/AccountsViewModel.swift", 34, "priya-raman", "person", False,
         "Design wants a \"Last updated\" line under stale amounts. Is that in this PR?"),
        ("inline", "Sources/Accounts/BalanceCache.swift", 3, "harborline-ci[bot]", "bot", True,
         "New public type `CachedBalance` has no documentation comment."),
        ("general", None, None, "jonas-weber", "person", False,
         "Cold launch on an iPhone 12 goes from a 2.1 s spinner to balances at once. Nice."),
        ("general", None, None, "harborline-ci[bot]", "bot", False,
         "Build 4175 passed: unit tests, snapshot tests, SwiftLint."),
    ],
    "Shows the last known balances at launch while the request runs, so the accounts screen is "
    "never empty offline.\n\n## Changes\n- New `BalanceCache` on disk\n- `AccountsViewModel` shows "
    "cached balances first and a stale state on failure",
)

TRANSFER_VALIDATION = story(
    "Move transfer validation into TransferFormModel",
    "refactor/transfer-form-model",
    "Validation moves out of the view into a testable model. The move drops one rule and changes "
    "how the amount is parsed.",
    {
        "Sources/Transfers/TransferFormModel.swift": (1, [
            "+import Foundation",
            "+import Observation",
            "+",
            "+@Observable",
            "+final class TransferFormModel {",
            "+    var amountText = \"\"",
            "+    var recipientIBAN = \"\"",
            "+    var reference = \"\"",
            "+",
            "+    var amount: Decimal? {",
            "+        Decimal(string: amountText)",
            "+    }",
            "+",
            "+    var canSubmit: Bool {",
            "+        guard let amount, amount > 0 else { return false }",
            "+        return !recipientIBAN.isEmpty",
            "+    }",
            "+}",
        ]),
        "Sources/Transfers/TransferFormView.swift": (52, [
            "-    private var canSubmit: Bool {",
            "-        guard let amount = formatter.number(from: amountText)?.decimalValue else { return false }",
            "-        return amount > 0 && amount <= account.available && IBAN.isValid(recipientIBAN)",
            "-    }",
            "-",
            "     var body: some View {",
            "         Form {",
            "-            TextField(\"Amount\", text: $amountText)",
            "+            TextField(\"Amount\", text: $model.amountText)",
            "             Button(\"Send\", action: submit)",
            "-                .disabled(!canSubmit)",
            "+                .disabled(!model.canSubmit)",
            "         }",
            "     }",
        ]),
    },
    [
        finding("Sources/Transfers/TransferFormModel.swift", 15, "bug", "critical", "high",
                "The available-balance check is gone",
                "The view refused an amount above `account.available`. `canSubmit` now accepts any "
                "positive amount, so the user can submit a transfer the server will decline. "
                "Pass the available balance to the model and keep the upper bound."),
        finding("Sources/Transfers/TransferFormModel.swift", 11, "bug", "warning", "high",
                "Amounts with a decimal comma no longer parse",
                "`Decimal(string:)` uses the `en_US_POSIX` format. In a German or French locale, "
                "\"12,50\" parses as 12. The view used the localized formatter. Use "
                "`Decimal(amountText, format: .number)` with the current locale."),
        finding("Sources/Transfers/TransferFormModel.swift", 16, "bug", "warning", "medium",
                "The IBAN is only checked for emptiness",
                "`IBAN.isValid` was replaced by `!recipientIBAN.isEmpty`. An IBAN with a typing "
                "mistake now reaches the payments service. Call `IBAN.isValid` here."),
        finding("Sources/Transfers/TransferFormModel.swift", 4, "style", "nitpick", "medium",
                "`@Observable` class without `@MainActor`",
                "The model is read by SwiftUI and mutated from text fields. Mark it `@MainActor` "
                "as the other form models are."),
    ],
    [
        ("inline", "Sources/Transfers/TransferFormModel.swift", 15, "maya-okafor", "person", False,
         "Where did the available-balance rule go? I do not see it in the model."),
        ("inline", "Sources/Transfers/TransferFormView.swift", 56, "harborline-ci[bot]", "bot", False,
         "Snapshot `TransferFormView_empty` changed by 0.4%."),
        ("general", None, None, "tomas-lind", "person", False,
         "Thanks for this, the view was impossible to unit test."),
        ("general", None, None, "harborline-ci[bot]", "bot", False,
         "Build 4169 failed: `TransferFormSnapshotTests` (1 of 212)."),
    ],
    "Moves the transfer form's state and validation out of the view so it can be unit tested.\n\n"
    "## Changes\n- New `TransferFormModel`\n- `TransferFormView` binds to the model",
)

IBAN_CHECK = story(
    "Validate IBAN checksums before submitting a payment",
    "feature/iban-checksum",
    "Adds a mod-97 checksum to IBAN validation. The arithmetic overflows for long IBANs, and the "
    "country table is incomplete.",
    {
        "Sources/PaymentsKit/IBAN.swift": (12, [
            " public enum IBAN {",
            "     public static func isValid(_ raw: String) -> Bool {",
            "-        let iban = raw.replacing(\" \", with: \"\")",
            "-        return iban.count >= 15 && iban.count <= 34",
            "+        let iban = raw.replacing(\" \", with: \"\").uppercased()",
            "+        guard let length = lengths[String(iban.prefix(2))], iban.count == length else {",
            "+            return false",
            "+        }",
            "+        let rearranged = iban.dropFirst(4) + iban.prefix(4)",
            "+        let digits = rearranged.map { String($0.wholeNumberValue ?? Int($0.asciiValue! - 55)) }.joined()",
            "+        return Int(digits)! % 97 == 1",
            "     }",
            " ",
            "+    private static let lengths = [\"DE\": 22, \"FR\": 27, \"NL\": 18, \"ES\": 24, \"IT\": 27]",
            " }",
        ]),
        "Tests/PaymentsKitTests/IBANTests.swift": (1, [
            "+import Testing",
            "+@testable import PaymentsKit",
            "+",
            "+struct IBANTests {",
            "+    @Test func acceptsValidGermanIBAN() {",
            "+        #expect(IBAN.isValid(\"DE89 3704 0044 0532 0130 00\"))",
            "+    }",
            "+",
            "+    @Test func rejectsWrongChecksum() {",
            "+        #expect(!IBAN.isValid(\"DE88 3704 0044 0532 0130 00\"))",
            "+    }",
            "+}",
        ]),
    },
    [
        finding("Sources/PaymentsKit/IBAN.swift", 20, "bug", "critical", "high",
                "`Int(digits)!` overflows and crashes for every real IBAN",
                "A 22-character German IBAN expands to 24 digits; `Int` holds 19. `Int(digits)` returns "
                "nil and the force unwrap traps, so the new test crashes instead of passing. "
                "Compute the remainder piecewise: fold each digit with `(remainder * 10 + digit) % 97`."),
        finding("Sources/PaymentsKit/IBAN.swift", 19, "bug", "warning", "high",
                "A non-alphanumeric character crashes validation",
                "`$0.asciiValue!` traps for a non-ASCII character, and a hyphen produces a negative "
                "number. User-typed input reaches this function. Reject any character outside "
                "A-Z and 0-9 before the conversion."),
        finding("Sources/PaymentsKit/IBAN.swift", 23, "bug", "warning", "medium",
                "Only five countries are accepted",
                "The old check accepted any length from 15 to 34. An Austrian, Belgian or Polish IBAN "
                "is now refused. Use the full SEPA length table, or fall back to the range check "
                "for countries the table does not list."),
        finding("Tests/PaymentsKitTests/IBANTests.swift", "acceptsValidGermanIBAN", "testing", "suggestion", "medium",
                "No test for lowercase, spaces at the ends, or an unknown country",
                "The two tests cover one valid and one invalid German IBAN. Add cases for the inputs "
                "the function now normalizes or rejects."),
    ],
    [
        ("inline", "Sources/PaymentsKit/IBAN.swift", 20, "daniel-kovacs", "person", False,
         "Does this fit in an `Int`? The number looks very long."),
        ("inline", "Sources/PaymentsKit/IBAN.swift", 23, "ingrid-solberg", "person", False,
         "Norway is missing (NO, 15 characters). We have customers there."),
        ("general", None, None, "harborline-ci[bot]", "bot", False,
         "Build 977 failed: `IBANTests.acceptsValidGermanIBAN` crashed."),
        ("general", None, None, "samir-haddad", "person", False,
         "The iOS app calls this on every keystroke, so it must never trap."),
    ],
    "Rejects mistyped IBANs on the device before a payment is submitted.\n\n## Changes\n"
    "- Mod-97 checksum in `IBAN.isValid`\n- Per-country length table\n- Two tests",
)

QUEUE_CANCELLATION = story(
    "Make PaymentQueue cancellation-safe",
    "fix/payment-queue-cancellation",
    "A cancelled submission no longer stays in the queue. One path can still submit a payment twice.",
    {
        "Sources/PaymentsKit/PaymentQueue.swift": (30, [
            " public actor PaymentQueue {",
            "     private var pending: [Payment.ID: Payment] = [:]",
            " ",
            "     public func submit(_ payment: Payment) async throws -> Receipt {",
            "         pending[payment.id] = payment",
            "-        let receipt = try await transport.send(payment)",
            "-        pending[payment.id] = nil",
            "-        return receipt",
            "+        defer { pending[payment.id] = nil }",
            "+        return try await withTaskCancellationHandler {",
            "+            try await transport.send(payment)",
            "+        } onCancel: {",
            "+            Task { await self.transport.abort(payment.id) }",
            "+        }",
            "     }",
            " ",
            "     public func retryPending() async {",
            "         for payment in pending.values {",
            "-            _ = try? await transport.send(payment)",
            "+            _ = try? await submit(payment)",
            "         }",
            "     }",
            " }",
        ]),
    },
    [
        finding("Sources/PaymentsKit/PaymentQueue.swift", "try? await submit(payment)", "bug", "critical", "high",
                "`retryPending` can send a payment that is already in flight",
                "`pending` holds a payment for the whole `send`. A retry that runs during that time "
                "calls `submit` for the same payment, and the transport receives it twice. "
                "Without an idempotency key the customer is charged twice. Track in-flight ids "
                "separately and skip them here."),
        finding("Sources/PaymentsKit/PaymentQueue.swift", "transport.abort", "bug", "warning", "medium",
                "Abort races with a send that already succeeded",
                "The cancellation handler starts an unstructured task. It can reach the transport "
                "after `send` returned a receipt, and then aborts a completed payment. "
                "Check `Task.isCancelled` after `send`, and make `abort` a no-op for a settled id."),
        finding("Sources/PaymentsKit/PaymentQueue.swift", "defer {", "errorHandling", "suggestion", "medium",
                "A failed payment is removed from `pending`",
                "`defer` clears the entry on every exit, so a payment that failed on a transport "
                "error is no longer retried by `retryPending`. Clear it only on success or cancellation."),
    ],
    [
        ("inline", "Sources/PaymentsKit/PaymentQueue.swift", "try? await submit(payment)", "samir-haddad", "person", False,
         "Is a payment still in `pending` while it is being sent? Then this loop re-sends it."),
        ("general", None, None, "harborline-ci[bot]", "bot", False,
         "Build 981 passed: 148 tests."),
        ("general", None, None, "ingrid-solberg", "person", False,
         "This should fix the stuck spinner that QA reported on the transfer screen."),
    ],
    "A cancelled submission stayed in `pending` and was retried later.\n\n## Changes\n"
    "- `submit` clears its entry on every exit and aborts the transport call on cancellation\n"
    "- `retryPending` goes through `submit`",
)

STORIES = {
    ("harborline/ios-app", 1): BALANCE_CACHE,
    ("harborline/ios-app", 2): TOKEN_REFRESH,
    ("harborline/ios-app", 3): TRANSFER_VALIDATION,
    ("harborline/payments-kit", 1): IBAN_CHECK,
    ("harborline/payments-kit", 2): QUEUE_CANCELLATION,
    ("harborline/payments-kit", 3): IBAN_CHECK,
}

# Titles for pull requests that are listed but have no story of their own.
OTHER_TITLES = {
    "harborline/ios-app": {
        4: "Add biometric unlock to the session gate",
        5: "Adopt typed throws in the networking layer",
        6: "Fix VoiceOver labels on the transactions list",
        7: "Show pending transfers in the activity feed",
        8: "Remove the legacy onboarding flow",
    },
    "harborline/payments-kit": {
        3: "Accept IBANs for all SEPA countries",
        4: "Add idempotency keys to transfer requests",
        5: "Document the webhook signature check",
    },
}


def new_side_lines(story):
    """New-file line number of every line the diff shows on its new side, per path."""
    numbered = {}
    for path, (start, lines) in story["files"].items():
        is_new_file = not any(line[:1] in (" ", "-") for line in lines)
        number = 1 if is_new_file else start
        for line in lines:
            if line[:1] in (" ", "+"):
                numbered[(path, number)] = line[1:]
                number += 1
    return numbered


def resolve_anchors(story):
    """A finding or thread may name its line by a piece of the line's text; find the number."""
    numbered = new_side_lines(story)

    def line_for(path, where):
        if not isinstance(where, str):
            if (path, where) not in numbered:
                raise ValueError(f"{path}:{where} is not on the new side of the diff")
            return where
        matches = [number for (candidate, number), text in numbered.items()
                   if candidate == path and where in text]
        if len(matches) != 1:
            raise ValueError(f"{where!r} matches {len(matches)} lines in {path}")
        return matches[0]

    for item in story["findings"]:
        item["line"] = line_for(item["file"], item["line"])
    story["threads"] = [
        (kind, path, line_for(path, line) if kind == "inline" else None, *rest)
        for kind, path, line, *rest in story["threads"]
    ]


for _story in {id(value): value for value in STORIES.values()}.values():
    resolve_anchors(_story)


def story_for(repo, number):
    """The story a pull request shows; listed-only pull requests borrow one for their code."""
    if (repo, number) in STORIES:
        return STORIES[(repo, number)]
    fallback = [value for (story_repo, _), value in sorted(STORIES.items()) if story_repo == repo]
    return fallback[number % len(fallback)]


def title(repo, number):
    return OTHER_TITLES.get(repo, {}).get(number) or story_for(repo, number)["title"]


def author(repo, number):
    return AUTHORS[(number - 1 + REPOS.index(repo) * 3) % len(AUTHORS)]


def reviewer(repo, number):
    return REVIEWERS[(number + REPOS.index(repo)) % len(REVIEWERS)]


def diff(repo, number):
    """A unified diff built from the story's hunks, with correct hunk headers."""
    chunks = []
    for path, (start, lines) in story_for(repo, number)["files"].items():
        old_count = sum(1 for line in lines if line[:1] in (" ", "-"))
        new_count = sum(1 for line in lines if line[:1] in (" ", "+"))
        if old_count == 0:
            chunks.append(f"diff --git a/{path} b/{path}\nnew file mode 100644\n--- /dev/null\n+++ b/{path}\n"
                          f"@@ -0,0 +1,{new_count} @@\n")
        else:
            chunks.append(f"diff --git a/{path} b/{path}\n--- a/{path}\n+++ b/{path}\n"
                          f"@@ -{start},{old_count} +{start},{new_count} @@\n")
        chunks.append("".join(line + "\n" for line in lines))
    return "".join(chunks)


def changed_files(repo, number):
    return list(story_for(repo, number)["files"])


# MARK: - Builders, one per file the generator writes. Shapes match generate_fixtures.py.

def pr_list_entry(repo, number, count):
    return {
        "title": title(repo, number),
        "author": author(repo, number),
        "reviewRequests": [{"login": reviewer(repo, number)}] if number % 2 == 0 else [],
        "assignees": [{"login": reviewer(repo, number + 1)}] if number % 3 == 0 else [],
        "files": [{"filename": path} for path in changed_files(repo, number)],
    }


def pr_detail(repo, number):
    chosen = story_for(repo, number)
    return {
        "title": title(repo, number),
        "body": chosen["body"],
        "comments": [{"author": reviewer(repo, number), "body": "Reviewing this today."}],
        "commitHeadline": title(repo, number),
        "changedFiles": changed_files(repo, number),
        "author": author(repo, number),
        "headRefName": chosen["branch"],
    }


def recommendations_block(findings):
    import json
    return "<recommendations>\n" + json.dumps(findings, indent=2) + "\n</recommendations>\n"


def review_markdown(repo, number):
    chosen = story_for(repo, number)
    sections = {}
    for item in chosen["findings"]:
        sections.setdefault(item["type"], []).append(item)
    headings = {"bug": "Bugs", "security": "Security", "style": "Style", "testing": "Testing",
                "errorHandling": "Error handling"}
    body = [f"# Review: {title(repo, number)}", "", "## Summary", chosen["summary"], ""]
    for kind, items in sections.items():
        body.append(f"## {headings.get(kind, kind.title())}")
        for item in items:
            body.append(f"- **{item['title']}** (`{item['file']}:{item['line']}`). {item['comment']}")
        body.append("")
    symbols = ", ".join(f"`{path.split('/')[-1]}`" for path in chosen["files"])
    body += ["<context_summary>", f"PR intent: {chosen['title']}.", f"Key files: {symbols}.",
             "Files read outside the diff: none.", "Open questions: none.", "</context_summary>", ""]
    return "\n".join(body) + recommendations_block(chosen["findings"])


def review_output(repo, number):
    return {
        "markdown": review_markdown(repo, number),
        "toolCalls": [{"name": "Read", "summary": f"Read {path}"} for path in changed_files(repo, number)]
                     + [{"name": "Grep", "summary": "Grep callers of the changed functions"}],
    }


def conversation_threads(repo, number):
    threads = []
    for index, (kind, path, line, who, who_kind, resolved, text) in enumerate(story_for(repo, number)["threads"]):
        identity = f"{repo.replace('/', '-')}-{number}-{index}"
        threads.append({
            "id": f"thread-{identity}", "kind": kind, "filePath": path, "line": line,
            "isResolved": resolved, "isOutdated": False,
            "comments": [{
                "id": f"comment-{identity}", "databaseId": 4000 + number * 100 + index,
                "author": who, "authorKind": who_kind, "body": text,
                "url": f"https://github.com/{repo}/pull/{number}#discussion-{identity}",
            }],
        })
    return threads


def investigation(repo, number):
    chosen = story_for(repo, number)
    if chosen is IBAN_CHECK:
        return {
            "summary": "Confirmed. `Int(digits)!` traps for every IBAN the length table accepts.",
            "evidence": "- `IBAN.swift:20`: the shortest accepted IBAN (NL, 18 characters) expands to 20 digits; "
                        "`Int.max` has 19\n"
                        "- `Int(digits)` returns nil above `Int.max`, and line 20 force-unwraps it\n"
                        "- `TransferForm.swift:41` calls `IBAN.isValid` on each keystroke with no guard\n"
                        "- `IBANTests.acceptsValidGermanIBAN` crashed in build 977, which matches",
        }
    first = chosen["findings"][0]
    return {
        "summary": f"Confirmed: {first['title'].lower()} at `{first['file']}:{first['line']}`.",
        "evidence": f"- `{first['file']}:{first['line']}` is on the changed path\n"
                    "- No caller guards against this case\n- No test covers it",
    }


# The first IBAN finding has a fixed id, so the seeded chat below belongs to it.
CHAT_FINDING_ID = "8A1F0C52-3B7E-4D19-9C64-2E5D7A90B311"
IBAN_CHECK["findings"][0]["id"] = CHAT_FINDING_ID


def chats(repo, number):
    """A saved Ask conversation for the review, or None."""
    if story_for(repo, number) is not IBAN_CHECK:
        return None
    turns = [
        ("Would `UInt64` be enough here, or does it overflow too?",
         "It overflows too. `UInt64.max` has 20 digits, and a German IBAN expands to 24. No fixed-width "
         "integer holds the longest case: a 34-character IBAN can expand to 60 digits or more.\n\n"
         "The usual fix keeps the number small. Fold the digits one at a time:\n\n"
         "```swift\nvar remainder = 0\nfor digit in digits.utf8 {\n"
         "    remainder = (remainder * 10 + Int(digit - 48)) % 97\n}\nreturn remainder == 1\n```\n\n"
         "`remainder` never passes 969, so the type does not matter.",
         "2024-01-09T09:12:00Z", "2024-01-09T09:12:21Z", 0.011),
        ("Is the force unwrap the only crash on this path?",
         "No. Line 19 has a second one: `$0.asciiValue!` traps for a non-ASCII character such as `é`. "
         "That is the second finding of this review. The piecewise loop fixes the overflow only, so "
         "reject characters outside A-Z and 0-9 first.",
         "2024-01-09T09:14:05Z", "2024-01-09T09:14:19Z", 0.006),
    ]
    return [{
        "recommendationId": CHAT_FINDING_ID,
        "turns": [{
            "id": f"9B000000-0000-0000-0000-00000000000{index + 1}", "question": question, "answer": answer,
            "wasStopped": False, "askedAt": asked, "answeredAt": answered,
            "usage": {"costUSD": cost, "inputTokens": 5200, "outputTokens": 240, "turns": 2,
                      "models": ["fake-fable-1"]},
        } for index, (question, answer, asked, answered, cost) in enumerate(turns)],
        "sessionId": "fake-chat-sess-3", "model": "fake-fable-1",
        "startedFromReviewer": True, "updatedAt": "2024-01-09T09:14:19Z",
    }]


# Per-repository review guidance, as a team would write it.
GUIDANCE = {
    "harborline/ios-app": {
        "instructions": "Money is `Decimal`, never `Double`.\n"
                        "Tokens and Keychain values never reach a log, also not in debug builds.\n"
                        "Flag a new screen that has no VoiceOver label.\n"
                        "Do not comment on formatting; SwiftFormat runs in CI.",
        "files": ["CLAUDE.md", "docs/architecture/networking.md"],
    },
    "harborline/payments-kit": {
        "instructions": "This is a public SDK. Flag every change to a `public` signature as high.\n"
                        "Validation must never trap on user input.\n"
                        "Legacy callbacks are being removed; do not review style there.",
        "files": ["CLAUDE.md", "docs/api-stability.md"],
    },
}


NOTES = [
    ("harborline/ios-app", ["Sources/Session/**"], "Never log tokens or Keychain values, not even in debug builds."),
    (None, [], "Money is `Decimal`. Flag any `Double` used for an amount."),
    ("harborline/payments-kit", ["Sources/PaymentsKit/Legacy/**"], "Legacy callbacks are being removed; do not review style there."),
]

WATCHER_NOTES = {
    "reviewed": "Review completed", "needsYou": "Waiting for your review",
    "notReady": "Checks and merge state need attention", "oversized": "Above the configured size limit",
    "failed": "Provider stopped before producing a review",
}
