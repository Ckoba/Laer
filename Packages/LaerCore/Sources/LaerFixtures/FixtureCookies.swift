#if DEBUG
import Foundation

/// Synthetic HTTPS cookies and their names as seen in a request header.
public enum FixtureCookies {
    public static func make(_ name: String, domain: String, path: String = "/", expires: Date? = nil) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "v", .domain: domain, .path: path, .secure: "TRUE"]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)!
    }

    public static func names(in header: String?) -> [String] {
        (header ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .compactMap { $0.split(separator: "=").first.map(String.init) }
    }
}

#endif
