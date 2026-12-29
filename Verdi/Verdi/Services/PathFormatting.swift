import Foundation

/// Utility for formatting file paths with configurable display depth
enum PathFormatting {
    /// Format a file path with configurable folder depth
    /// - Parameters:
    ///   - path: Full file path
    ///   - depth: Number of parent folders to include (0 = filename only, 1 = parent + filename)
    /// - Returns: Shortened path string
    static func shortenPath(_ path: String, depth: Int) -> String {
        guard !path.isEmpty else { return "" }
        let components = path.split(separator: "/").map(String.init)
        guard components.count > depth else { return path }
        let startIndex = max(0, components.count - depth - 1)
        return components[startIndex...].joined(separator: "/")
    }
}
