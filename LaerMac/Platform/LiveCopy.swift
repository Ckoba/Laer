import Foundation
import LaerCore

/// A copy of the app for live checks and testers (`just live-launch`, `just qa`): its bundle ID contains `.live-`.
/// It runs on made or copied data only and is told to try everything, so it has no way to a real account: no browser
/// sign-in, no website session, no site lookup, no network of its own and none of the real app's Keychain items.
/// Release builds are never one.
enum LiveCopy {
    #if DEBUG
    /// Lets a test act as a live copy.
    @TaskLocal static var inTest = false

    /// The app and the test hosts never have this suffix.
    static let isBuild = Bundle.main.bundleIdentifier?.contains(".live-") == true

    static var isOn: Bool { isBuild || inTest }

    /// The Keychain service `name`, or one of the copy's own.
    static func keychainService(_ name: String) -> String {
        isOn ? "\(name).\(Bundle.main.bundleIdentifier ?? "live")" : name
    }
    #else
    static let isBuild = false
    static let isOn = false
    static func keychainService(_ name: String) -> String { name }
    #endif

    struct NoNetwork: ReadTransport {
        func send(_ request: ReadRequest) async throws -> ReadResponse { throw URLError(.notConnectedToInternet) }
    }
}

extension SiteDirectory {
    /// The public site lookup. A live copy asks nobody and shows the lookup as unavailable.
    static var app: SiteDirectory { LiveCopy.isOn ? SiteDirectory(transport: LiveCopy.NoNetwork()) : SiteDirectory() }
}
