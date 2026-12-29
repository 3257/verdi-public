import Foundation

/// Version envelope written around every JSON file the app owns:
///
/// ```json
/// { "schemaVersion": 1, "payload": ... }
/// ```
///
/// Files written before the envelope existed are a bare payload (an array or an object) and are
/// read as version 0; the next save rewrites them in the envelope. Each store declares its own
/// current version and, when it bumps it, a `migrate` step that brings older payload JSON forward.
enum StorageSchema {
    /// The version a store reads and writes; per file, not app-wide
    typealias Version = Int

    /// Bare payloads written before the envelope was introduced
    static let legacyVersion: Version = 0

    private static let versionKey = "schemaVersion"
    private static let payloadKey = "payload"

    /// Rewrites payload JSON from `from` to the caller's current version. Called once per step with
    /// the version the data is at; return the payload data at `from + 1` or higher.
    typealias Migration = (_ from: Version, _ payload: Data) throws -> Data

    enum Error: Swift.Error, Equatable {
        /// The file was written by a newer app and its payload no longer decodes here
        case newerThanSupported(found: Version, supported: Version)
        /// The envelope is present but malformed
        case malformedEnvelope
    }

    // MARK: Decode

    /// Decodes an enveloped or a legacy bare payload.
    ///
    /// Newer files are still read when their payload decodes (Codable ignores unknown keys), so a
    /// downgrade does not lose data silently; a payload that does not decode throws
    /// `newerThanSupported` so the store can refuse to overwrite the file.
    static func decode<Payload: Decodable>(
        _ type: Payload.Type,
        from data: Data,
        version current: Version,
        decoder: JSONDecoder = JSONDecoder(),
        migrate: Migration? = nil
    ) throws -> Payload {
        let (found, payloadData) = try split(data)
        var version = found
        var payload = payloadData
        while version < current, let migrate {
            let next = try migrate(version, payload)
            // A migration must make progress; treat "unchanged" as one step forward
            payload = next
            version += 1
        }
        do {
            return try decoder.decode(Payload.self, from: payload)
        } catch where found > current {
            throw Error.newerThanSupported(found: found, supported: current)
        }
    }

    /// Whether `data` is an envelope, and at which version; nil for a legacy bare payload
    static func version(of data: Data) -> Version? {
        (try? JSONDecoder().decode(Header.self, from: data))?.schemaVersion
    }

    // MARK: Encode

    static func encode<Payload: Encodable>(
        _ payload: Payload,
        version: Version,
        encoder: JSONEncoder = StorageSchema.defaultEncoder
    ) throws -> Data {
        try encoder.encode(Envelope(schemaVersion: version, payload: payload))
    }

    static var defaultEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    // MARK: Internals

    private struct Header: Decodable {
        let schemaVersion: Version
    }

    private struct Envelope<Payload: Encodable>: Encodable {
        let schemaVersion: Version
        let payload: Payload
    }

    /// Separates the version from the raw payload bytes so migrations can work on JSON, not on
    /// already-typed values. Legacy files come back whole at version 0.
    private static func split(_ data: Data) throws -> (Version, Data) {
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            return (legacyVersion, data)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = object[payloadKey] else {
            throw Error.malformedEnvelope
        }
        // fragmentsAllowed so a scalar payload would still round-trip
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed])
        return (header.schemaVersion, payloadData)
    }
}
