import Foundation

/// Decides which cookies a native request may carry: only those for the given hosts, never the identity provider's.
/// Domain matching follows RFC 6265: a host-only cookie goes to its own host, a domain cookie also to its subdomains.
public enum CookieScope {
    public static func filter(_ cookies: [HTTPCookie], forHosts hosts: [String]) -> [HTTPCookie] {
        cookies.filter { cookie in hosts.contains { matches(cookie, host: $0) } }
    }

    public static func matches(_ cookie: HTTPCookie, host: String) -> Bool {
        let host = host.lowercased()
        let domain = cookie.domain.lowercased()
        guard !host.isEmpty, !domain.isEmpty else { return false }
        guard domain.hasPrefix(".") else { return host == domain }
        let bare = domain.dropFirst()
        guard !bare.isEmpty else { return false }
        return host == bare || (host.hasSuffix(domain) && !isAddressLiteral(host))
    }

    /// The `Cookie` header for an HTTPS request to `url`, by domain, path and expiry. Nil when none apply.
    public static func header(for url: URL, cookies: [HTTPCookie], now: Date = Date()) -> String? {
        guard url.scheme == "https", let host = url.host() else { return nil }
        let requested = url.path(percentEncoded: true)
        let path = requested.isEmpty ? "/" : requested
        let matching = cookies.filter { cookie in
            matches(cookie, host: host) && (cookie.expiresDate.map { $0 > now } ?? true)
                && pathMatches(cookie.path, path)
        }
        return matching.isEmpty ? nil : HTTPCookie.requestHeaderFields(with: matching)["Cookie"]
    }

    static func pathMatches(_ cookiePath: String, _ path: String) -> Bool {
        path == cookiePath || path.hasPrefix(cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/")
    }

    private static func isAddressLiteral(_ host: String) -> Bool {
        host.contains(":") || host.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
    }
}
