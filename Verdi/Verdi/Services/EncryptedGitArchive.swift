import Foundation
import CryptoKit
import CommonCrypto
import Security

/// Export encryption is deliberately independent of authoritative Application Support storage.
/// Only encrypted bytes and nonsecret cryptographic parameters are written to a mirror.
enum EncryptedGitArchive {
    static let manifestName = ".verdi-archive.json"
    static let iterations = 600_000
    static let sentinel = Data("Verdi encrypted export archive v1".utf8)

    enum Failure: Error, LocalizedError, Equatable {
        case missingPassword, authentication, unsupportedFormat, unsafePath, plaintextArchive, encryptedDestination, keychain, readableDestination
        var errorDescription: String? {
            switch self {
            case .missingPassword: "Encrypted exports are locked. Enter your export password in Settings → Notes & Findings. Local records remain available."
            case .authentication: "The export password is incorrect or the archive is damaged. No local records were imported."
            case .unsupportedFormat: "This encrypted archive uses an unsupported or invalid format."
            case .unsafePath: "The archive contains an unsafe file path."
            case .plaintextArchive: "This folder contains existing files or Git history. Choose a fresh encrypted archive folder; preserve and migrate the original archive separately before pushing."
            case .encryptedDestination: "This is an encrypted archive. Keep Encrypt exported files enabled, or choose a different folder for plaintext exports."
            case .keychain: "Keychain could not remember the password. Exports remain unlocked for this session; keep your recovery copy and enter the password again after relaunch."
            case .readableDestination: "Save the readable copy outside the encrypted archive and outside a Git repository, such as Downloads."
            }
        }
    }

    struct Header: Codable, Equatable, Sendable {
        var version = 1
        var kdf = "PBKDF2-HMAC-SHA256"
        var rounds = EncryptedGitArchive.iterations
        var salt: Data
        var cipher = "AES-256-GCM"

        func validate() throws {
            // Bound hostile KDF parameters before doing any expensive work.
            guard version == 1, kdf == "PBKDF2-HMAC-SHA256", cipher == "AES-256-GCM",
                  rounds >= EncryptedGitArchive.iterations, rounds <= 2_000_000,
                  salt.count == 32 else { throw Failure.unsupportedFormat }
        }
        var authenticatedBytes: Data {
            // Canonical, unambiguous AAD authenticates every format/derivation parameter.
            Data("Verdi|\(version)|\(kdf)|\(rounds)|\(salt.base64EncodedString())|\(cipher)".utf8)
        }
    }

    struct Sealed: Codable, Sendable {
        var header: Header
        var nonce: Data
        var tag: Data
        var ciphertext: Data
    }

    struct File: Codable, Equatable, Sendable {
        var path: String
        var data: Data
    }

    static func newHeader() throws -> Header {
        var salt = Data(count: 32)
        let status = salt.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw Failure.unsupportedFormat }
        return Header(salt: salt)
    }

    /// PBKDF2 is intentionally bounded; callers derive once per archive, not once per record.
    static func key(password: String, header: Header) throws -> SymmetricKey {
        guard !password.isEmpty else { throw Failure.missingPassword }
        try header.validate()
        let passwordBytes = Array(password.utf8)
        var derived = Data(count: 32)
        let status = passwordBytes.withUnsafeBytes { passwordBuffer in
            header.salt.withUnsafeBytes { saltBuffer in
                derived.withUnsafeMutableBytes { output in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.baseAddress!.assumingMemoryBound(to: Int8.self), passwordBuffer.count,
                        saltBuffer.baseAddress!.assumingMemoryBound(to: UInt8.self), saltBuffer.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(header.rounds),
                        output.baseAddress!.assumingMemoryBound(to: UInt8.self), output.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.unsupportedFormat }
        defer { derived.resetBytes(in: derived.startIndex..<derived.endIndex) }
        return SymmetricKey(data: derived)
    }

    static func seal(_ bytes: Data, header: Header, key: SymmetricKey) throws -> Data {
        try header.validate()
        let box = try AES.GCM.seal(bytes, using: key, authenticating: header.authenticatedBytes)
        return try JSONEncoder().encode(Sealed(header: header, nonce: Data(box.nonce), tag: box.tag, ciphertext: box.ciphertext))
    }

    static func open(_ bytes: Data, header: Header, key: SymmetricKey) throws -> Data {
        do {
            let sealed = try JSONDecoder().decode(Sealed.self, from: bytes)
            try sealed.header.validate()
            guard sealed.header == header, sealed.nonce.count == 12, sealed.tag.count == 16 else { throw Failure.authentication }
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: sealed.nonce), ciphertext: sealed.ciphertext, tag: sealed.tag)
            return try AES.GCM.open(box, using: key, authenticating: header.authenticatedBytes)
        } catch { throw Failure.authentication }
    }

    static func validatePath(_ path: String) throws {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { throw Failure.unsafePath }
    }

    /// Keyed names prevent guessing repository names from predictable, unkeyed hashes.
    static func filename(path: String, key: SymmetricKey) throws -> String {
        try validatePath(path)
        let namingKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data(),
            info: Data("Verdi filename key v1".utf8), outputByteCount: 32)
        let mac = HMAC<SHA256>.authenticationCode(for: Data("Verdi export filename v1|\(path)".utf8), using: namingKey)
        return mac.map { String(format: "%02x", $0) }.joined() + ".enc"
    }

    static func header(in directory: URL) throws -> Header {
        let url = directory.appending(path: manifestName)
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.unsafePath }
        let bytes = try Data(contentsOf: url)
        guard let sealed = try? JSONDecoder().decode(Sealed.self, from: bytes) else { throw Failure.authentication }
        try sealed.header.validate()
        return sealed.header
    }

    static func authenticate(directory: URL, header: Header, key: SymmetricKey) throws {
        guard try open(Data(contentsOf: directory.appending(path: manifestName)), header: header, key: key) == sentinel
        else { throw Failure.authentication }
    }

    /// Authenticate *all* files before returning any plaintext to an importer. Renames, symlinks,
    /// malformed payloads, duplicate paths and files from a different archive are rejected.
    static func read(directory: URL, key: SymmetricKey, header: Header) throws -> [File] {
        try authenticate(directory: directory, header: header, key: key)
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        var files: [File] = []
        var paths = Set<String>()
        for url in urls where url.pathExtension == "enc" {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else { throw Failure.authentication }
            let payload = try open(Data(contentsOf: url), header: header, key: key)
            guard let file = try? JSONDecoder().decode(File.self, from: payload) else { throw Failure.authentication }
            try validatePath(file.path)
            guard try filename(path: file.path, key: key) == url.lastPathComponent, paths.insert(file.path).inserted else { throw Failure.authentication }
            files.append(file)
        }
        return files
    }

    static func write(_ file: File, directory: URL, header: Header, key: SymmetricKey) throws -> URL {
        let name = try filename(path: file.path, key: key)
        let destination = directory.appending(path: name)
        if let values = try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true { throw Failure.unsafePath }
        let bytes = try seal(JSONEncoder().encode(file), header: header, key: key)
        try bytes.write(to: destination, options: .atomic)
        return destination
    }

    /// This never deletes or migrates files. An existing plaintext archive needs separate review.
    static func requireCleanDestination(_ directory: URL, wholeGitRepository: Bool = false) throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            let directoryValues = try directory.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard directoryValues.isSymbolicLink != true else { throw Failure.unsafePath }
            let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])
            let hasManifest = urls.contains { $0.lastPathComponent == manifestName }
            if !hasManifest, urls.contains(where: { $0.pathExtension == "enc" }) { throw Failure.authentication }
            for url in urls where url.lastPathComponent != ".git" && url.lastPathComponent != ".DS_Store" {
                guard url.lastPathComponent == manifestName || (url.pathExtension == "enc" && url.deletingPathExtension().lastPathComponent.count == 64),
                      try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.plaintextArchive }
            }
        }
        var probe = directory
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
        if (try? ReviewWorktreePool.git(["rev-parse", "--is-inside-work-tree"], in: probe)) != nil {
            // A dedicated archive must not push old plaintext from elsewhere in the same repo.
            let scope = wholeGitRepository ? [] : ["--", directory.path]
            let history = try ReviewWorktreePool.git(["log", "--all", "--format=", "--name-only"] + scope, in: probe)
            for path in history.split(separator: "\n") {
                let url = URL(fileURLWithPath: String(path))
                guard url.lastPathComponent == manifestName || (url.pathExtension == "enc" && url.deletingPathExtension().lastPathComponent.count == 64)
                else { throw Failure.plaintextArchive }
            }
        }
    }
}

/// Separate Keychain item; never modify GitHub/provider credentials. Failed updates keep the old
/// item intact. No silent secret persistence to preferences, diagnostics or fixture runs.
enum ExportPasswordKeychain {
    static let service = "com.verdi.export-encryption"
    static let account = "archive-password-v1"
    static func read() throws -> String? {
        #if FIXTURE_RUNTIME
        throw EncryptedGitArchive.Failure.missingPassword
        #else
        var result: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else { throw EncryptedGitArchive.Failure.missingPassword }
        return value
        #endif
    }
    static func save(_ password: String) throws {
        #if FIXTURE_RUNTIME
        throw EncryptedGitArchive.Failure.keychain
        #else
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess else { throw EncryptedGitArchive.Failure.keychain }
        } else if status != errSecSuccess { throw EncryptedGitArchive.Failure.keychain }
        #endif
    }
    static func forget() throws {
        #if !FIXTURE_RUNTIME
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw EncryptedGitArchive.Failure.keychain }
        #endif
    }
}

protocol ExportPasswordStore: Sendable {
    func read() throws -> String?
    func save(_ password: String) throws
}

struct SystemExportPasswordStore: ExportPasswordStore {
    func read() throws -> String? { try ExportPasswordKeychain.read() }
    func save(_ password: String) throws { try ExportPasswordKeychain.save(password) }
}

@MainActor @Observable
final class ExportEncryptionSession {
    static let shared = ExportEncryptionSession()
    private(set) var password: String?
    var problem: String?
    private var keys: [EncryptedGitArchive.Header: SymmetricKey] = [:]
    private let passwordStore: any ExportPasswordStore

    init(passwordStore: any ExportPasswordStore = SystemExportPasswordStore()) { self.passwordStore = passwordStore }

    func unlock(_ password: String) {
        self.password = password
        keys.removeAll()
        problem = nil
    }
    func lock() { password = nil; keys.removeAll(); problem = nil }
    func resolvedPassword() throws -> String {
        if let password, !password.isEmpty { return password }
        if let saved = try passwordStore.read(), !saved.isEmpty { unlock(saved); return saved }
        throw EncryptedGitArchive.Failure.missingPassword
    }
    func rememberPassword() throws {
        guard let password else { throw EncryptedGitArchive.Failure.missingPassword }
        try passwordStore.save(password)
    }
    func key(for header: EncryptedGitArchive.Header) throws -> SymmetricKey {
        if let cached = keys[header] { return cached }
        let value = try EncryptedGitArchive.key(password: resolvedPassword(), header: header)
        keys[header] = value
        return value
    }
}

extension EncryptedGitArchive.Header: Hashable {}

/// Serializes export filesystem/crypto work away from SwiftUI. Secrets and derived keys stay
/// in memory only; switching passwords clears the worker's key cache.
actor GitExportWorker {
    static let shared = GitExportWorker()
    /// Archive checks and commits run git synchronously, and key derivation is deliberately slow.
    /// A dedicated queue keeps that blocking work off Swift's cooperative pool. The methods stay
    /// synchronous, so a commit cannot interleave with another export write.
    private let queue = DispatchSerialQueue(label: "com.verdi.git-export", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var password: String?
    private var keys: [EncryptedGitArchive.Header: SymmetricKey] = [:]

    private func key(for header: EncryptedGitArchive.Header, password: String?) throws -> SymmetricKey {
        guard let password else { throw EncryptedGitArchive.Failure.missingPassword }
        if self.password != password { self.password = password; keys.removeAll() }
        if let key = keys[header] { return key }
        let key = try EncryptedGitArchive.key(password: password, header: header)
        keys[header] = key
        return key
    }

    func write(_ data: Data, path: String, directory: URL, encrypt: Bool,
               dedicated: Bool, password: String?) throws -> URL {
        try Task.checkCancellation()
        return try GitExportFiles.writeRecord(data, path: path, directory: directory,
            encrypt: encrypt, dedicated: dedicated) { try self.key(for: $0, password: password) }
    }

    func read(path: String, directory: URL, encrypt: Bool, password: String?) throws -> Data? {
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path) {
            let header = try EncryptedGitArchive.header(in: directory)
            let key = try key(for: header, password: password)
            return try EncryptedGitArchive.read(directory: directory, key: key, header: header).first { $0.path == path }?.data
        }
        if encrypt { try EncryptedGitArchive.requireCleanDestination(directory); return nil }
        let file = directory.appending(path: path)
        return FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }

    func clearSecrets() { password = nil; keys.removeAll() }

    func verificationSummaries(repositories: [ConfiguredRepository], password: String?) throws -> [VerificationRunSummary] {
        try Task.checkCancellation()
        let summaries = ReviewLedgerSync.loadVerifications(repositories: repositories, password: password)
        try Task.checkCancellation()
        return summaries
    }

    func readFiles(directory: URL, password: String) throws -> [EncryptedGitArchive.File] {
        try Task.checkCancellation()
        let header = try EncryptedGitArchive.header(in: directory)
        return try EncryptedGitArchive.read(directory: directory,
            key: key(for: header, password: password), header: header)
    }

    func preflight(directories: [URL], password: String?) throws -> [String: [EncryptedGitArchive.File]] {
        var snapshots: [String: [EncryptedGitArchive.File]] = [:]
        for directory in directories {
            try Task.checkCancellation()
            let files: [EncryptedGitArchive.File]
            if FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path) {
                guard let password = try password ?? ExportPasswordKeychain.read() else { throw EncryptedGitArchive.Failure.missingPassword }
                files = try readFiles(directory: directory, password: password)
            } else { files = try GitExportFiles.readAll(directory: directory, password: password) }
            for file in files { try GitExportFiles.validatePayload(file) }
            snapshots[directory.path] = files
        }
        return snapshots
    }

    func ledger(repositories: [ConfiguredRepository], password: String?) -> [ReviewLedgerEntry] {
        ReviewLedgerSync.load(repositories: repositories, password: password)
    }

    func ledgerCounts(repositories: [ConfiguredRepository], password: String?) -> (reviews: Int, verifications: Int) {
        (ReviewLedgerSync.load(repositories: repositories, password: password).count,
         ReviewLedgerSync.loadVerifications(repositories: repositories, password: password).count)
    }

    func unlock(directories: [URL], password: String, dedicated: Bool, remember: Bool) throws -> String? {
        for directory in directories {
            try Task.checkCancellation()
            try EncryptedGitArchive.requireCleanDestination(directory, wholeGitRepository: dedicated)
            if FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path) {
                _ = try readFiles(directory: directory, password: password)
            }
        }
        try Task.checkCancellation()
        do {
            if remember { try ExportPasswordKeychain.save(password) }
            else { try ExportPasswordKeychain.forget() }
            return nil
        } catch { return error.localizedDescription }
    }

    func saveReadable(_ file: EncryptedGitArchive.File, to destination: URL, archives: [URL]) throws {
        try Task.checkCancellation()
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let target = parent.appending(path: destination.lastPathComponent)
        for archive in archives {
            let root = archive.resolvingSymlinksInPath().standardizedFileURL.path
            guard parent.path != root, !parent.path.hasPrefix(root + "/") else {
                throw EncryptedGitArchive.Failure.readableDestination
            }
        }
        var ancestor = parent
        while true {
            try Task.checkCancellation()
            let isBareRepository = ["HEAD", "objects", "refs"].allSatisfy {
                FileManager.default.fileExists(atPath: ancestor.appending(path: $0).path)
            }
            guard !isBareRepository,
                  !FileManager.default.fileExists(atPath: ancestor.appending(path: ".git").path) else {
                throw EncryptedGitArchive.Failure.readableDestination
            }
            if ancestor.path == "/" || ancestor.path.isEmpty { break }
            let nextPath = (ancestor.path as NSString).deletingLastPathComponent
            if nextPath == ancestor.path || nextPath.isEmpty { break }
            ancestor = URL(fileURLWithPath: nextPath, isDirectory: true)
        }
        // Atomic replacement does not follow a destination symlink; no plaintext temp file is
        // ever created in the source archive. The user explicitly chose this readable copy.
        try file.data.write(to: target, options: .atomic)
    }

    func commit(in directory: URL, push: Bool, encrypt: Bool, dedicated: Bool,
                password: String?) -> (committed: Bool, pushed: Bool, problems: [String]) {
        guard !Task.isCancelled else { return (false, false, ["Export cancelled."]) }
        return ReviewNotesSync.commitRecord(in: directory, push: push, encrypt: encrypt,
                                           dedicated: dedicated, password: password)
    }
}

/// One I/O boundary for every mirror type, including human-readable companions and ledgers.
@MainActor
enum GitExportFiles {
    static func write(_ data: Data, path: String, directory: URL,
                      encrypt: Bool = ReviewNotesSyncSettings.encryptExports,
                      session: ExportEncryptionSession = .shared,
                      dedicated: Bool = ReviewNotesSyncSettings.mode == .dedicated) throws -> URL {
        do {
            if encrypt { _ = try session.resolvedPassword() }
            let written = try writeRecord(data, path: path, directory: directory,
                                          encrypt: encrypt, dedicated: dedicated, keyForHeader: session.key)
            session.problem = nil
            return written
        } catch {
            session.problem = error is EncryptedGitArchive.Failure ? error.localizedDescription : "Could not write the export. Local records were kept."
            throw error
        }
    }

    /// Shared safety boundary used by synchronous recovery checks and the background writer.
    nonisolated static func writeRecord(_ data: Data, path: String, directory: URL,
        encrypt: Bool, dedicated: Bool,
        keyForHeader: (EncryptedGitArchive.Header) throws -> SymmetricKey) throws -> URL {
        try EncryptedGitArchive.validatePath(path)
        let manifest = directory.appending(path: EncryptedGitArchive.manifestName)
        let encrypted = FileManager.default.fileExists(atPath: manifest.path)
        if !encrypted, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil), files.contains(where: { $0.pathExtension == "enc" }) {
            throw EncryptedGitArchive.Failure.authentication
        }
        guard encrypt || !encrypted else { throw EncryptedGitArchive.Failure.encryptedDestination }
        if !encrypt {
            let destination = directory.appending(path: path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            return destination
        }
        // Resolve the password and inspect the destination before creating anything.
        try EncryptedGitArchive.requireCleanDestination(directory, wholeGitRepository: dedicated)
        let header = try encrypted ? EncryptedGitArchive.header(in: directory) : EncryptedGitArchive.newHeader()
        let key = try keyForHeader(header)
        if encrypted {
            _ = try EncryptedGitArchive.read(directory: directory, key: key, header: header)
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try EncryptedGitArchive.seal(EncryptedGitArchive.sentinel, header: header, key: key).write(to: manifest, options: .atomic)
        }
        return try EncryptedGitArchive.write(.init(path: path, data: data), directory: directory, header: header, key: key)
    }

    static func writeAsync(_ data: Data, path: String, directory: URL) async throws -> URL {
        do {
            let encrypt = ReviewNotesSyncSettings.encryptExports
            let dedicated = ReviewNotesSyncSettings.mode == .dedicated
            let password = try operationPassword(required: encrypt)
            let file = try await GitExportWorker.shared.write(data, path: path, directory: directory,
                encrypt: encrypt, dedicated: dedicated, password: password)
            ExportEncryptionSession.shared.problem = nil
            return file
        } catch {
            ExportEncryptionSession.shared.problem = error is EncryptedGitArchive.Failure ? error.localizedDescription : "Could not write the export. Local records were kept."
            throw error
        }
    }

    static func readAsync(path: String, directory: URL) async throws -> Data? {
        do {
            let encrypt = ReviewNotesSyncSettings.encryptExports
            let password = try operationPassword(required: encrypt)
            return try await GitExportWorker.shared.read(path: path, directory: directory,
                encrypt: encrypt, password: password)
        } catch {
            ExportEncryptionSession.shared.problem = error is EncryptedGitArchive.Failure ? error.localizedDescription : "Could not read the export archive. Local records were kept."
            throw error
        }
    }

    static func read(path: String, directory: URL) throws -> Data? {
        if FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path) {
            return try readForSession(directory: directory).first { $0.path == path }?.data
        }
        guard !ReviewNotesSyncSettings.encryptExports else {
            // Empty new destination is fine; plaintext archives are never interpreted as encrypted.
            try EncryptedGitArchive.requireCleanDestination(directory)
            return nil
        }
        let url = directory.appending(path: path)
        return FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
    }

    static func readForSession(directory: URL) throws -> [EncryptedGitArchive.File] {
        if let configuration = ReviewExportContext.configuration, !configuration.usesSessionPassword {
            return try readAll(directory: directory, password: configuration.password)
        }
        do {
            if FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path) {
                let header = try EncryptedGitArchive.header(in: directory)
                return try EncryptedGitArchive.read(directory: directory, key: ExportEncryptionSession.shared.key(for: header), header: header)
            }
            return try readAll(directory: directory)
        } catch {
            ExportEncryptionSession.shared.problem = error is EncryptedGitArchive.Failure ? error.localizedDescription : "Could not read the export archive. Local records were kept."
            throw error
        }
    }

    nonisolated static func readAll(directory: URL, password: String? = nil) throws -> [EncryptedGitArchive.File] {
        let manifest = directory.appending(path: EncryptedGitArchive.manifestName)
        if FileManager.default.fileExists(atPath: manifest.path) {
            let header = try EncryptedGitArchive.header(in: directory)
            let injected = ReviewExportContext.configuration.map { !$0.usesSessionPassword } ?? false
            guard let value = try password ?? (injected ? nil : ExportPasswordKeychain.read()) else { throw EncryptedGitArchive.Failure.missingPassword }
            let key = try EncryptedGitArchive.key(password: value, header: header)
            return try EncryptedGitArchive.read(directory: directory, key: key, header: header)
        }
        if ReviewNotesSyncSettings.encryptExports {
            try EncryptedGitArchive.requireCleanDestination(directory)
            return []
        }
        // Foundation can abbreviate /private/var to /var even after resolving symlinks. Use the
        // filesystem's canonical spelling for containment, matching directory enumeration.
        let rootPath = directory.withUnsafeFileSystemRepresentation { path -> String? in
            guard let path, let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        } ?? directory.path
        let root = URL(fileURLWithPath: rootPath)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var files: [EncryptedGitArchive.File] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            guard ["json", "md"].contains(url.pathExtension) else { continue }
            guard url.path.hasPrefix(rootPath + "/") else { throw EncryptedGitArchive.Failure.unsafePath }
            files.append(.init(path: String(url.path.dropFirst(rootPath.count + 1)), data: try Data(contentsOf: url)))
        }
        return files
    }

    /// Validate every selected destination before the Settings action mutates any local store.
    static func preflightImport(repositories: [ConfiguredRepository]) throws -> [String: [EncryptedGitArchive.File]] {
        let directories = try configuredDirectories(repositories: repositories)
        var snapshots: [String: [EncryptedGitArchive.File]] = [:]
        for directory in directories {
            let files = try readForSession(directory: directory)
            for file in files { try validatePayload(file) }
            snapshots[directory.path] = files
        }
        return snapshots
    }

    static func preflightImportAsync(repositories: [ConfiguredRepository]) async throws -> [String: [EncryptedGitArchive.File]] {
        let directories = try configuredDirectories(repositories: repositories)
        let password = ReviewNotesSyncSettings.encryptExports
            ? try ExportEncryptionSession.shared.resolvedPassword() : ExportEncryptionSession.shared.password
        return try await GitExportWorker.shared.preflight(directories: directories, password: password)
    }

    nonisolated static func validatePayload(_ file: EncryptedGitArchive.File) throws {
        if file.path.hasPrefix("documents/") || file.path.hasSuffix(".md") {
            guard String(data: file.data, encoding: .utf8) != nil else { throw EncryptedGitArchive.Failure.authentication }
        } else if file.path.hasSuffix(".feedback.json") {
            let envelope = try JSONDecoder().decode(RecordEnvelope<FeedbackRecord>.self, from: file.data)
            guard envelope.schemaVersion <= RecordEnvelope<FeedbackRecord>.currentSchemaVersion else { throw EncryptedGitArchive.Failure.unsupportedFormat }
        } else if file.path.hasSuffix(".reviews.json") {
            let envelope = try JSONDecoder().decode(RecordEnvelope<ReviewLedgerEntry>.self, from: file.data)
            guard envelope.schemaVersion <= RecordEnvelope<ReviewLedgerEntry>.currentSchemaVersion else { throw EncryptedGitArchive.Failure.unsupportedFormat }
        } else if file.path.hasSuffix(".verifications.json") {
            let envelope = try JSONDecoder().decode(RecordEnvelope<VerificationRunSummary>.self, from: file.data)
            guard envelope.schemaVersion <= RecordEnvelope<VerificationRunSummary>.currentSchemaVersion else { throw EncryptedGitArchive.Failure.unsupportedFormat }
        } else if file.path.hasSuffix(".json") {
            _ = try StorageSchema.decode([ReviewNote].self, from: file.data, version: ReviewNotesStore.schemaVersion)
        } else { throw EncryptedGitArchive.Failure.unsupportedFormat }
    }

    static func configuredDirectories(repositories: [ConfiguredRepository]) throws -> [URL] {
        let directories: [URL]
        switch ReviewNotesSyncSettings.mode {
        case .dedicated:
            let path = ReviewNotesSyncSettings.dedicatedPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { throw EncryptedGitArchive.Failure.unsafePath }
            directories = [URL(fileURLWithPath: (path as NSString).expandingTildeInPath)]
        case .inRepository:
            try EncryptedGitArchive.validatePath(ReviewNotesSyncSettings.repositoryFolder)
            directories = repositories.compactMap { $0.resolvedClone?.path.appending(path: ReviewNotesSyncSettings.repositoryFolder) }
        }
        return directories
    }

    static func operationPassword(required: Bool) throws -> String? {
        if let configuration = ReviewExportContext.configuration, !configuration.usesSessionPassword {
            if required, configuration.password == nil { throw EncryptedGitArchive.Failure.missingPassword }
            return configuration.password
        }
        return required ? try ExportEncryptionSession.shared.resolvedPassword() : ExportEncryptionSession.shared.password
    }
}
