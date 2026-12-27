import Foundation
import LaerCore
import Security

/// Removes the website-session cookies an earlier Laer saved in the Keychain, so sign-out still clears them.
/// Nothing writes them any more.
@MainActor
struct SessionVault {
    static var service: String { LiveCopy.keychainService("app.laer.Laer.session") }

    let site: Site

    /// True when no saved cookies remain afterwards, including when there were none.
    @discardableResult
    func clear() -> Bool {
        Keychain.delete(baseQuery, operation: "session clear")
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: String(site.customerId),
        ]
    }
}
