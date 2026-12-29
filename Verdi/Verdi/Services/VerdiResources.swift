import Foundation

/// Resource ownership follows the module, not the executable running it.
/// In the fixture app these sources compile into the executable; Bundle(for:) resolves that too.
enum VerdiResources {
    static var bundle: Bundle { Bundle(for: ResourceAnchor.self) }
    private final class ResourceAnchor: NSObject {}

    /// A bundled text file such as `PaletteLicenses.txt`; nil when the bundle does not hold it
    static func text(named name: String, withExtension fileExtension: String) -> String? {
        bundle.url(forResource: name, withExtension: fileExtension)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}
