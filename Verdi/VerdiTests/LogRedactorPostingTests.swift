import Foundation
import Sentry
import Testing
@testable import Verdi

@Suite("Log redactor: posted and saved review text")
struct LogRedactorPostingTests {
    private let code = """
    git remote add origin git@github.com:org/repo.git
    let cache = "/home/runner/work/repo/cache"
    let owner = "dev@example.com"
    """

    @Test("Posted text keeps the PR's own code: addresses and other home folders are not rewritten")
    func postingKeepsCode() {
        #expect(LogRedactor.scrubForPosting(code, homeDirectory: "/Users/alice") == code)
    }

    @Test("Posted text masks tokens and shortens this Mac's home folder only")
    func postingMasksSecretsAndOwnHome() {
        let text = "See /Users/alice/.verdi/worktrees/r and /Users/alicex/a with ghp_abcdefghijklmnopqrstuvwxyz0123"
        #expect(LogRedactor.scrubForPosting(text, homeDirectory: "/Users/alice")
                == "See ~/.verdi/worktrees/r and /Users/alicex/a with <token>")
    }

    @Test("Saved review text masks tokens and nothing else")
    func savedReviewMasksSecretsOnly() {
        #expect(LogRedactor.maskSecrets(code) == code)
        #expect(LogRedactor.maskSecrets("Authorization: Bearer abc.def") == "Authorization: Bearer <token>")
    }

    /// Shapes only: none of these strings is or was a credential
    @Test("Keys of other services are masked in logs, saved reviews and posted text", arguments: [
        ("key sk-proj-FAKEfake0000FAKEfake0000FAKEfake0000 leaked", "key <token> leaked"),
        ("OPENAI_API_KEY=sk-FAKEfake0000FAKEfake0000FAKEfake0000FAKEfake0000", "OPENAI_API_KEY=<token>"),
        ("aws_access_key_id = AKIAIOSFODNN7EXAMPLE", "aws_access_key_id = <token>"),
        ("temporary ASIAIOSFODNN7EXAMPLE.", "temporary <token>."),
        ("curl -H 'X-Auth: Bearer FAKE0000fake0000FAKE0000.fake-0000_x=='", "curl -H 'X-Auth: Bearer <token>'"),
        ("bearer fake0000fake0000fake0000 was printed", "bearer <token> was printed"),
        ("-----BEGIN RSA PRIVATE KEY-----\nFAKEFAKEFAKE+/0000\nFAKE==\n-----END RSA PRIVATE KEY-----\nafter",
         "<private key>\nafter"),
        (#"{"comment": "-----BEGIN OPENSSH PRIVATE KEY-----\nFAKE0000\n-----END OPENSSH PRIVATE KEY-----"}"#,
         #"{"comment": "<private key>"}"#),
        ("-----BEGIN PRIVATE KEY-----\nFAKE\n-----END PRIVATE KEY-----", "<private key>")
    ])
    func otherServiceKeysAreMasked(text: String, masked: String) {
        #expect(LogRedactor.maskSecrets(text) == masked)
        #expect(LogRedactor.scrubForPosting(text, homeDirectory: "/Users/alice") == masked)
        #expect(LogRedactor.scrub(text) == masked)
    }

    @Test("Text that only resembles a key is left as written", arguments: [
        "Send a Bearer token in the Authorization header; Bearer authentication is required.",
        #"request.setValue("Bearer \(token)", forHTTPHeaderField: "X-Auth")"#,
        "headers = {'X-Auth': f'Bearer {access_token_from_keychain}'}",
        "Bearer authenticationMiddlewareConfiguration",
        ".sk-loading-spinner-container-large { display: none }",
        "task-runner-with-a-very-long-hyphenated-name-2",
        "let sk = desk-lamp-and-risk-assessment-notes",
        "AKIA is the prefix of an access key id; AKIAEXAMPLE is too short",
        "MAKIAIOSFODNN7EXAMPLEX and akiaiosfodnn7example",
        "The file starts with -----BEGIN RSA PRIVATE KEY----- and the PR removes it. "
            + "Check that -----END RSA PRIVATE KEY----- is gone too.",
        "-----BEGIN CERTIFICATE-----\nFAKE0000\n-----END CERTIFICATE-----",
        "-----BEGIN PUBLIC KEY-----\nFAKE0000\n-----END PUBLIC KEY-----"
    ])
    func lookalikesAreKept(text: String) {
        #expect(LogRedactor.maskSecrets(text) == text)
        #expect(LogRedactor.scrubForPosting(text, homeDirectory: "/Users/alice") == text)
    }

    @Test("Sentry records no request URLs: network breadcrumbs and failed-request events are off")
    func sentryRecordsNoRequestURLs() {
        let options = Options()
        SentryStartOptions.apply(to: options, dsn: "https://public@example.invalid/1")
        #expect(!options.enableNetworkBreadcrumbs)
        #expect(!options.enableCaptureFailedRequests)
        #expect(!options.sendDefaultPii)
    }

    @Test("Log text still drops personal data")
    func logScrubUnchanged() {
        let scrubbed = LogRedactor.scrub(code)
        #expect(scrubbed.contains("<email>"))
        #expect(scrubbed.contains("~/work/repo/cache"))
    }
}
