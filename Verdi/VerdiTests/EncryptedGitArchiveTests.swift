import Foundation
import CryptoKit
import Testing
@testable import Verdi

@Suite("Encrypted Git exports")
struct EncryptedGitArchiveTests {
    private let password = "A long recovery passphrase for this disposable test only"

    @Test("Readable copies preserve ciphertext and reject archive and Git destinations")
    func readableCopy() async throws {
        let (directory, header, key) = try archive()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = EncryptedGitArchive.File(path: "documents/repo/pr-1.md", data: Data("# Review\nFinding evidence".utf8))
        let encrypted = try EncryptedGitArchive.write(file, directory: directory, header: header, key: key)
        let before = try Data(contentsOf: encrypted)
        let worker = GitExportWorker()
        let recovered = try await worker.readFiles(directory: directory, password: password)
        #expect(recovered.count == 1)
        let copies = FileManager.default.temporaryDirectory.appending(path: "readable-copies-\(UUID())")
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copies) }
        let output = copies.appending(path: "review.md")
        try await worker.saveReadable(recovered[0], to: output, archives: [directory])
        #expect(try Data(contentsOf: output) == file.data)
        #expect(try Data(contentsOf: encrypted) == before)
        do {
            try await worker.saveReadable(file, to: directory.appending(path: "plain.md"), archives: [directory])
            Issue.record("Readable copy was allowed inside the archive")
        } catch {
            #expect(error as? EncryptedGitArchive.Failure == .readableDestination)
        }
        try FileManager.default.createDirectory(at: copies.appending(path: ".git"), withIntermediateDirectories: true)
        do {
            try await worker.saveReadable(file, to: copies.appending(path: "blocked.md"), archives: [directory])
            Issue.record("Readable copy was allowed inside Git")
        } catch {
            #expect(error as? EncryptedGitArchive.Failure == .readableDestination)
        }
        #expect(!FileManager.default.fileExists(atPath: copies.appending(path: "blocked.md").path))
    }

    private func archive() throws -> (URL, EncryptedGitArchive.Header, SymmetricKey) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "encrypted-archive-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let header = try EncryptedGitArchive.newHeader()
        let key = try EncryptedGitArchive.key(password: password, header: header)
        try EncryptedGitArchive.seal(EncryptedGitArchive.sentinel, header: header, key: key)
            .write(to: directory.appending(path: EncryptedGitArchive.manifestName), options: .atomic)
        return (directory, header, key)
    }

    @Test("All record types round trip with opaque names and fresh nonces")
    func roundTrip() throws {
        let (directory, header, key) = try archive()
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = ["private-owner__private-repo.json", "private-owner__private-repo.md",
                     "private-owner__private-repo.feedback.json", "private-owner__private-repo.reviews.json",
                     "private-owner__private-repo.verifications.json", "documents/private-owner__private-repo/pr-123-private-sha.md"]
        let secret = Data("Private source code and /Users/private/path".utf8)
        for path in paths {
            let url = try EncryptedGitArchive.write(.init(path: path, data: secret), directory: directory, header: header, key: key)
            #expect(url.lastPathComponent.count == 68)
            let first = try Data(contentsOf: url)
            #expect(!String(decoding: first, as: UTF8.self).contains("private-owner"))
            #expect(!String(decoding: first, as: UTF8.self).contains("Private source"))
            _ = try EncryptedGitArchive.write(.init(path: path, data: secret), directory: directory, header: header, key: key)
            let second = try Data(contentsOf: url)
            let firstBox = try JSONDecoder().decode(EncryptedGitArchive.Sealed.self, from: first)
            let secondBox = try JSONDecoder().decode(EncryptedGitArchive.Sealed.self, from: second)
            #expect(firstBox.nonce != secondBox.nonce)
        }
        // A different machine needs only the password and public archive parameters.
        let recoveredKey = try EncryptedGitArchive.key(password: password, header: EncryptedGitArchive.header(in: directory))
        let recovered = try EncryptedGitArchive.read(directory: directory, key: recoveredKey, header: header)
        #expect(Set(recovered.map(\.path)) == Set(paths))
        #expect(recovered.allSatisfy { $0.data == secret })
        #expect(try EncryptedGitArchive.newHeader().salt != header.salt)
    }

    @Test("Wrong password, tampering and header changes reject the whole archive")
    func authenticationFailures() throws {
        let (directory, header, key) = try archive()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try EncryptedGitArchive.write(.init(path: "owner__repo.json", data: Data("[]".utf8)), directory: directory, header: header, key: key)
        let wrong = try EncryptedGitArchive.key(password: "a different long passphrase", header: header)
        #expect(throws: EncryptedGitArchive.Failure.authentication) {
            try EncryptedGitArchive.read(directory: directory, key: wrong, header: header)
        }
        var sealed = try JSONDecoder().decode(EncryptedGitArchive.Sealed.self, from: Data(contentsOf: url))
        sealed.ciphertext[0] ^= 1
        try JSONEncoder().encode(sealed).write(to: url)
        #expect(throws: EncryptedGitArchive.Failure.authentication) {
            try EncryptedGitArchive.read(directory: directory, key: key, header: header)
        }
        var alteredHeader = header
        alteredHeader.rounds += 1
        #expect(throws: EncryptedGitArchive.Failure.authentication) {
            try EncryptedGitArchive.authenticate(directory: directory, header: alteredHeader, key: key)
        }
        alteredHeader.rounds = Int.max
        #expect(throws: EncryptedGitArchive.Failure.unsupportedFormat) {
            try EncryptedGitArchive.key(password: password, header: alteredHeader)
        }
        #expect(throws: EncryptedGitArchive.Failure.missingPassword) {
            try EncryptedGitArchive.key(password: "", header: header)
        }
    }

    @Test("Unsafe paths, renamed files and missing manifests cannot overwrite local data")
    func unsafeArchives() throws {
        let (directory, header, key) = try archive()
        defer { try? FileManager.default.removeItem(at: directory) }
        for path in ["../outside.md", "/Users/someone/data", "documents//file.md", "documents/./file.md", "documents/../file.md"] {
            #expect(throws: EncryptedGitArchive.Failure.unsafePath) {
                try EncryptedGitArchive.write(.init(path: path, data: Data()), directory: directory, header: header, key: key)
            }
        }
        let url = try EncryptedGitArchive.write(.init(path: "global.json", data: Data("[]".utf8)), directory: directory, header: header, key: key)
        let renamed = directory.appending(path: String(repeating: "a", count: 64) + ".enc")
        try FileManager.default.moveItem(at: url, to: renamed)
        #expect(throws: EncryptedGitArchive.Failure.authentication) {
            try EncryptedGitArchive.read(directory: directory, key: key, header: header)
        }
        try FileManager.default.removeItem(at: directory.appending(path: EncryptedGitArchive.manifestName))
        #expect(throws: EncryptedGitArchive.Failure.authentication) {
            try EncryptedGitArchive.requireCleanDestination(directory)
        }
    }

    @Test("Fresh encrypted Git history contains no plaintext records or repository paths")
    func encryptedGitHistory() throws {
        let (directory, header, key) = try archive()
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = Data("private-code-marker: owner/private-repo /Users/private/source.swift".utf8)
        _ = try EncryptedGitArchive.write(.init(path: "owner__private-repo.feedback.json", data: record), directory: directory, header: header, key: key)
        _ = try ReviewWorktreePool.git(["init", "--quiet"], in: directory)
        _ = try ReviewWorktreePool.git(["add", "--", "."], in: directory)
        _ = try ReviewWorktreePool.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Encrypted archive"], in: directory)
        let objects = try ReviewWorktreePool.git(["rev-list", "--objects", "--all"], in: directory)
        #expect(!objects.contains("private-repo"))
        for line in objects.split(separator: "\n") {
            let id = String(line.split(separator: " ")[0])
            let contents = try ReviewWorktreePool.git(["cat-file", "-p", id], in: directory)
            #expect(!contents.contains("private-code-marker"))
            #expect(!contents.contains("owner/private-repo"))
            #expect(!contents.contains("/Users/private"))
        }
        try EncryptedGitArchive.requireCleanDestination(directory)
    }

    @Test("Existing plaintext history stays intact and blocks encrypted export")
    func preservePlaintextHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "plaintext-archive-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try ReviewWorktreePool.git(["init", "--quiet"], in: directory)
        let file = directory.appending(path: "owner__repo.json")
        try Data("Original local archive".utf8).write(to: file)
        _ = try ReviewWorktreePool.git(["add", "--", "."], in: directory)
        _ = try ReviewWorktreePool.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Original plaintext"], in: directory)
        let originalHead = try ReviewWorktreePool.git(["rev-parse", "HEAD"], in: directory)
        #expect(throws: EncryptedGitArchive.Failure.plaintextArchive) {
            try EncryptedGitArchive.requireCleanDestination(directory)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "Original local archive")
        // Even deleting the working copy does not make old history safe to push.
        try FileManager.default.removeItem(at: file)
        #expect(throws: EncryptedGitArchive.Failure.plaintextArchive) {
            try EncryptedGitArchive.requireCleanDestination(directory)
        }
        #expect(try ReviewWorktreePool.git(["rev-parse", "HEAD"], in: directory) == originalHead)
        #expect(throws: EncryptedGitArchive.Failure.plaintextArchive) {
            try EncryptedGitArchive.requireCleanDestination(directory.appending(path: "new-empty-subfolder"), wholeGitRepository: true)
        }
    }

    private struct FailingKeychain: ExportPasswordStore {
        func read() throws -> String? { throw EncryptedGitArchive.Failure.missingPassword }
        func save(_ password: String) throws { throw EncryptedGitArchive.Failure.keychain }
    }

    @Test("Encrypted notes recover into a separate local store and failed authentication changes nothing")
    @MainActor
    func recoverLocalRecords() throws {
        let (directory, header, key) = try archive()
        defer { try? FileManager.default.removeItem(at: directory) }
        let exportedNote = ReviewNote(repoPath: "owner/repo", text: "A recovered team convention")
        let bytes = try StorageSchema.encode([exportedNote], version: ReviewNotesStore.schemaVersion)
        _ = try EncryptedGitArchive.write(.init(path: "owner__repo.json", data: bytes), directory: directory, header: header, key: key)
        let storage = MemoryStorage()
        let store = ReviewNotesStore(storage: storage)
        store.add(ReviewNote(repoPath: nil, text: "An existing local note"))
        let before = storage.data
        let wrongKey = try EncryptedGitArchive.key(password: "incorrect recovery password", header: header)
        #expect(throws: EncryptedGitArchive.Failure.authentication) {
            let files = try EncryptedGitArchive.read(directory: directory, key: wrongKey, header: header)
            let notes = try files.flatMap { try StorageSchema.decode([ReviewNote].self, from: $0.data, version: ReviewNotesStore.schemaVersion) }
            store.merge(notes)
        }
        #expect(storage.data == before)
        let files = try GitExportFiles.readAll(directory: directory, password: password)
        for file in files { try GitExportFiles.validatePayload(file) }
        let restored = try files.flatMap { try StorageSchema.decode([ReviewNote].self, from: $0.data, version: ReviewNotesStore.schemaVersion) }
        #expect(store.merge(restored).added == 1)
        #expect(store.live.count == 2)
        #expect(store.live.contains { $0.text == "An existing local note" })
        #expect(store.live.contains { $0.text == "A recovered team convention" })
    }

    @Test("The actual export boundary blocks missing passwords and plaintext fallback")
    @MainActor
    func missingPasswordBlocksWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "export-boundary-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = ExportEncryptionSession(passwordStore: FailingKeychain())
        let record = Data("A private exported record".utf8)
        #expect(throws: EncryptedGitArchive.Failure.missingPassword) {
            try GitExportFiles.write(record, path: "owner__repo.json", directory: directory, encrypt: true, session: session)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        session.unlock(password)
        let exported = try GitExportFiles.write(record, path: "owner__repo.json", directory: directory, encrypt: true, session: session)
        let before = try Data(contentsOf: exported)
        session.lock()
        #expect(throws: EncryptedGitArchive.Failure.missingPassword) {
            try GitExportFiles.write(Data("Changed record".utf8), path: "owner__repo.json", directory: directory, encrypt: true, session: session)
        }
        #expect(try Data(contentsOf: exported) == before)
        #expect(throws: EncryptedGitArchive.Failure.encryptedDestination) {
            try GitExportFiles.write(record, path: "owner__repo.json", directory: directory, encrypt: false, session: session)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "owner__repo.json").path))
        #expect(throws: EncryptedGitArchive.Failure.missingPassword) {
            try GitExportFiles.readAll(directory: directory, password: "")
        }
        #expect(try GitExportFiles.readAll(directory: directory, password: password).first?.data == record)
    }
    private final class MemoryStorage: StorageProvider, @unchecked Sendable {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
    }

    @Test("Keychain failures never change local records or discard a session password")
    @MainActor
    func keychainRecovery() throws {
        let storage = MemoryStorage()
        let notes = ReviewNotesStore(storage: storage)
        notes.add(ReviewNote(repoPath: "owner/repo", text: "My local knowledge remains readable"))
        let before = storage.data
        let session = ExportEncryptionSession(passwordStore: FailingKeychain())
        #expect(throws: EncryptedGitArchive.Failure.missingPassword) { try session.resolvedPassword() }
        session.unlock(password)
        #expect(throws: EncryptedGitArchive.Failure.keychain) { try session.rememberPassword() }
        #expect(try session.resolvedPassword() == password)
        session.lock()
        #expect(throws: EncryptedGitArchive.Failure.missingPassword) { try session.resolvedPassword() }
        #expect(storage.data == before)
        #expect(ReviewNotesStore(storage: storage).live.first?.text == "My local knowledge remains readable")
        session.unlock(password)
        #expect(try session.resolvedPassword() == password)
    }
}
