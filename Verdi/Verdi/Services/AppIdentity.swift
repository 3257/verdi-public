import Foundation

/// Identifiers that saved data on the user's Mac depends on; changing one loses access to that data.
enum AppIdentity {
    static let keychainService = "com.verdi.credentials"
}
