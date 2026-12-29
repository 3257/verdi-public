import Foundation

/// DEBUG-only: Emits structured operation evidence for fixture runs.
/// Every fake service writes one JSON line per operation.
enum FixtureEvidence {
    nonisolated(unsafe) static var logFile: FileHandle?
    nonisolated(unsafe) static var fixedClock: Date = Date(timeIntervalSince1970: 1_700_000_000)
    private static let lock = NSLock()
    
    nonisolated static var isEnabled: Bool { FixtureContext.shared?.isActive ?? false }
    
    nonisolated static func record(_ op: String, _ details: [String: String] = [:]) {
        guard let handle = logFile else { return }
        
        var entry: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: fixedClock),
            "op": op
        ]
        for (k, v) in details { entry[k] = v }
        if let data = try? JSONSerialization.data(withJSONObject: entry),
           let line = String(data: data, encoding: .utf8) {
            lock.lock()
            handle.write((line + "\n").data(using: .utf8)!)
            lock.unlock()
        }
    }
    
    /// Call this from @MainActor context to sync the log file and clock
    @MainActor
    static func syncFromContext() {
        logFile = FixtureContext.shared?.evidenceLog
        fixedClock = FixtureContext.shared?.clock ?? Date(timeIntervalSince1970: 1_700_000_000)
    }
}