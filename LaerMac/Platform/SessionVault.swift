import Foundation
import LaerCore

/// Removes the website-session cookies an earlier Laer saved in the Keychain, so sign-out still clears them.
/// Nothing writes them any more.
@MainActor
struct SessionVault {
    static var service: String { LiveCopy.keychainService("app.laer.Laer.session") }

    let site: Site

    /// True when no saved cookies remain afterwards, including when there were none.
    @discardableResult
    func clear() -> Bool {
        Keychain.delete(Keychain.item(Self.service, of: site), operation: "session clear")
    }
}
