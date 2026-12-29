import Foundation

// MARK: - JSONL Export

extension ReplayEvent {
    /// Encode as a single JSON line (for JSONL export)
    public func toJSONLine() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [] // Compact, no pretty print

        guard let data = try? encoder.encode(self),
              let jsonString = String(data: data, encoding: .utf8) else {
            return nil
        }
        return jsonString
    }

    /// Decode from a JSON line
    public static func fromJSONLine(_ line: String) -> ReplayEvent? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let data = line.data(using: .utf8),
              let event = try? decoder.decode(ReplayEvent.self, from: data) else {
            return nil
        }
        return event
    }
}

// MARK: - SessionRecorder Export Extensions

public extension SessionRecorder {
    /// Export all events as JSONL (JSON Lines format)
    /// Use this output with the web-based replay viewer
    func exportJSONL() -> String {
        events.compactMap { $0.toJSONLine() }.joined(separator: "\n")
    }

    /// Export all events as human-readable text log
    func exportReadable() -> String {
        var lines: [String] = []

        lines.append("=== Session Replay Log ===")
        lines.append("Exported: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("Events: \(events.count) (total recorded: \(totalEventsRecorded))")
        lines.append("")

        for event in events {
            lines.append(event.formatted())
        }

        return lines.joined(separator: "\n")
    }

    /// Export events as JSON array (alternative to JSONL)
    func exportJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        guard let data = try? encoder.encode(events),
              let jsonString = String(data: data, encoding: .utf8) else {
            return nil
        }
        return jsonString
    }

    /// Parse JSONL string and return events
    static func parseJSONL(_ jsonl: String) -> [ReplayEvent] {
        jsonl
            .split(separator: "\n")
            .compactMap { ReplayEvent.fromJSONLine(String($0)) }
    }
}
