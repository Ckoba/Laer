import Foundation

/// Which hosts Laer trusts with hosted files and with the website session's cookies, and which redirects
/// a hosted fetch follows. Pure rules; the app does the fetching.
public enum ItslearningHosts {
    /// itslearning's shared host for uploaded files, their download redirects and file pages.
    public static let resource = "resource.itslearning.com"
    private static let apex = "itslearning.com"
    private static let suffix = ".itslearning.com"

    /// HTTPS with the same host and port. Credentials in the address are refused separately.
    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme == "https" && rhs.scheme == "https"
            && lhs.host()?.lowercased() == rhs.host()?.lowercased()
            && (lhs.port ?? 443) == (rhs.port ?? 443)
    }

    /// Where a hosted file may come from: the institution's own origin, or an itslearning host on the
    /// default HTTPS port. Never plain HTTP, another port, a look-alike host or credentials in the address.
    public static func isHostedFile(_ url: URL, site: URL) -> Bool {
        guard let host = plainHTTPSHost(url) else { return false }
        return sameOrigin(url, site) || ((url.port ?? 443) == 443 && host.hasSuffix(suffix))
    }

    /// The hosts that hold the website session: the institution's own and the resource host.
    public static func sessionHosts(site: URL) -> [String] {
        [site.host()?.lowercased() ?? "", resource]
    }

    /// Only the session hosts receive the website session's cookies, and only for an institution on HTTPS.
    public static func receivesSessionCookies(_ url: URL, site: URL) -> Bool {
        guard site.scheme == "https", isHostedFile(url, site: site), let host = url.host() else { return false }
        return isSessionOrigin(scheme: "https", host: host, port: url.port, site: site)
    }

    /// A frame on a session host. `port` 0 or nil is the scheme's default.
    public static func isSessionOrigin(scheme: String, host: String, port: Int?, site: URL) -> Bool {
        guard scheme.lowercased() == "https", let siteHost = site.host()?.lowercased() else { return false }
        let host = host.lowercased()
        let port = port.flatMap { $0 == 0 ? nil : $0 } ?? 443
        if host == resource, port == 443 { return true }
        return host == siteHost && port == (site.port ?? 443)
    }

    /// Profile pictures get credentials on the hosted-file hosts and on itslearning's apex host.
    public static func isPictureHost(_ url: URL, site: URL?) -> Bool {
        guard let host = plainHTTPSHost(url) else { return false }
        if let site, sameOrigin(url, site) { return true }
        return (url.port ?? 443) == 443 && (host == apex || host.hasSuffix(suffix))
    }

    // MARK: Redirects

    /// Where a hosted fetch may be redirected to.
    public enum RedirectScope: Sendable, Equatable {
        /// Any redirect ends the fetch.
        case never
        /// Only the original request's origin.
        case sameOrigin
        /// Any hosted-file host of this institution.
        case hostedFile(site: URL)
        /// Any HTTPS host without credentials in the address.
        case anyHTTPS
    }

    public enum RedirectDecision: Sendable, Equatable {
        case refuse
        /// Credentials (cookies, Authorization) go along only while the hop stays on the original origin.
        case follow(carriesCredentials: Bool)
    }

    public static func redirect(from original: URL, to destination: URL, scope: RedirectScope) -> RedirectDecision {
        guard plainHTTPSHost(destination) != nil else { return .refuse }
        let same = sameOrigin(original, destination)
        switch scope {
        case .never: return .refuse
        case .sameOrigin: guard same else { return .refuse }
        case .hostedFile(let site): guard isHostedFile(destination, site: site) else { return .refuse }
        case .anyHTTPS: break
        }
        return .follow(carriesCredentials: same)
    }

    private static func plainHTTPSHost(_ url: URL) -> String? {
        guard url.scheme == "https", url.user() == nil, url.password() == nil,
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host
    }
}
