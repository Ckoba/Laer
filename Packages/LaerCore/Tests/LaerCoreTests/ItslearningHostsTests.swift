import Foundation
import LaerFixtures
import Testing
@testable import LaerCore

/// Host trust, cookie scope and redirect rules for hosted files. Every host is synthetic;
/// the look-alikes stand in for hostile servers.
@Suite struct ItslearningHostsTests {
    static let site = URL(string: "https://example.itslearning.com")!

    /// Addresses no rule may trust, whatever it is for.
    static let hostile = [
        "http://example.itslearning.com/file",
        "http://resource.itslearning.com/file",
        "https://example.itslearning.com:8443/file",
        "https://resource.itslearning.com:8443/file",
        "https://resource.itslearning.com:0/file",
        "https://example.itslearning.com.evil.test/file",
        "https://evilitslearning.com/file",
        "https://itslearning.com.evil.test/file",
        "https://user@example.itslearning.com/file",
        "https://user:secret@resource.itslearning.com/file",
        "https://example.itslearning.com@evil.test/file",
        "https://127.0.0.1/file",
        "https://[::1]/file",
        "https://example.itslearning.com./file",
        "ftp://example.itslearning.com/file",
        "HTTPS://example.itslearning.com/file",
        "https:///file",
    ]

    private func url(_ address: String) -> URL { URL(string: address)! }

    @Test func hostedFilesComeFromTheInstitutionOrItslearningHostsOverHTTPS() {
        for address in [
            "https://example.itslearning.com/file", "https://example.itslearning.com:443/file",
            "https://EXAMPLE.itslearning.com/file", "https://resource.itslearning.com/file",
            "https://other.itslearning.com/file", "https://a.b.itslearning.com/file",
        ] {
            #expect(ItslearningHosts.isHostedFile(url(address), site: Self.site), "\(address)")
        }
        for address in Self.hostile + ["https://itslearning.com/file"] {
            #expect(!ItslearningHosts.isHostedFile(url(address), site: Self.site), "\(address)")
        }
    }

    @Test func onlyTheInstitutionAndTheResourceHostReceiveSessionCookies() {
        for address in [
            "https://example.itslearning.com/file", "https://example.itslearning.com:443/file",
            "https://resource.itslearning.com/file", "https://RESOURCE.itslearning.com:443/file",
        ] {
            #expect(ItslearningHosts.receivesSessionCookies(url(address), site: Self.site), "\(address)")
        }
        for address in Self.hostile + ["https://other.itslearning.com/file", "https://itslearning.com/file"] {
            #expect(!ItslearningHosts.receivesSessionCookies(url(address), site: Self.site), "\(address)")
        }
        #expect(ItslearningHosts.sessionHosts(site: Self.site) == ["example.itslearning.com", "resource.itslearning.com"])
    }

    @Test func aSiteNotOnHTTPSGivesNoSessionCookiesToFiles() {
        let site = url("http://example.itslearning.com")
        for address in ["https://example.itslearning.com/file", "https://resource.itslearning.com/file"] {
            #expect(!ItslearningHosts.receivesSessionCookies(url(address), site: site), "\(address)")
        }
    }

    @Test func onlySessionOriginsCountAsItslearningsOwnFrames() {
        func frame(_ scheme: String, _ host: String, _ port: Int?) -> Bool {
            ItslearningHosts.isSessionOrigin(scheme: scheme, host: host, port: port, site: Self.site)
        }
        #expect(frame("https", "resource.itslearning.com", 0))
        #expect(frame("https", "resource.itslearning.com", nil))
        #expect(frame("https", "resource.itslearning.com", 443))
        #expect(frame("HTTPS", "Example.itslearning.com", 0))
        #expect(frame("https", "example.itslearning.com", 443))
        for (scheme, host, port) in [
            ("http", "resource.itslearning.com", 0), ("https", "resource.itslearning.com", 8443),
            ("http", "example.itslearning.com", 0), ("https", "example.itslearning.com", 8443),
            ("https", "other.itslearning.com", 0), ("https", "example.itslearning.com.evil.test", 0),
            ("https", "evilitslearning.com", 0), ("https", "127.0.0.1", 0), ("https", "", 0),
        ] {
            #expect(!frame(scheme, host, port), "\(scheme)://\(host):\(port)")
        }
    }

    @Test func picturesGetCredentialsOnlyOnItslearningHosts() {
        for address in [
            "https://example.itslearning.com/p.png", "https://resource.itslearning.com/p.png",
            "https://other.itslearning.com/p.png", "https://itslearning.com/p.png", "https://ITSLEARNING.com:443/p.png",
        ] {
            #expect(ItslearningHosts.isPictureHost(url(address), site: Self.site), "\(address)")
            #expect(ItslearningHosts.isPictureHost(url(address), site: nil), "\(address)")
        }
        for address in Self.hostile {
            #expect(!ItslearningHosts.isPictureHost(url(address), site: Self.site), "\(address)")
        }
    }

    @Test func sameOriginMeansHTTPSWithTheSameHostAndPort() {
        #expect(ItslearningHosts.sameOrigin(url("https://EXAMPLE.itslearning.com:443/a"), Self.site))
        // Credentials in the address are refused by every caller, not here.
        #expect(ItslearningHosts.sameOrigin(url("https://user@example.itslearning.com/a"), Self.site))
        for address in Self.hostile + ["https://other.itslearning.com/"] where !address.contains("user@example") {
            #expect(!ItslearningHosts.sameOrigin(url(address), Self.site), "\(address)")
        }
    }

    // MARK: Redirects

    @Test func redirectsNeverLeaveHTTPSOrCarryCredentialsOffTheOrigin() {
        let original = url("https://example.itslearning.com/file")
        func decide(_ target: String, _ scope: ItslearningHosts.RedirectScope) -> ItslearningHosts.RedirectDecision {
            ItslearningHosts.redirect(from: original, to: url(target), scope: scope)
        }
        let scopes: [ItslearningHosts.RedirectScope] = [.never, .sameOrigin, .hostedFile(site: Self.site), .anyHTTPS]
        for scope in scopes {
            for target in [
                "http://example.itslearning.com/next", "http://resource.itslearning.com/next",
                "https://user@example.itslearning.com/next", "https://user:secret@resource.itslearning.com/next",
                "ftp://example.itslearning.com/next", "HTTPS://example.itslearning.com/next", "https:///next",
            ] {
                #expect(decide(target, scope) == .refuse, "\(target) \(scope)")
            }
        }
        #expect(decide("https://example.itslearning.com/next", .never) == .refuse)
        #expect(decide("https://example.itslearning.com/next", .sameOrigin) == .follow(carriesCredentials: true))
        #expect(decide("https://resource.itslearning.com/next", .sameOrigin) == .refuse)

        let hosted = ItslearningHosts.RedirectScope.hostedFile(site: Self.site)
        #expect(decide("https://example.itslearning.com:443/next", hosted) == .follow(carriesCredentials: true))
        #expect(decide("https://resource.itslearning.com/next", hosted) == .follow(carriesCredentials: false))
        for target in Self.hostile + ["https://cdn.example.net/file"] {
            #expect(decide(target, hosted) == .refuse, "\(target)")
        }

        #expect(decide("https://files.example.net/bytes", .anyHTTPS) == .follow(carriesCredentials: false))
        #expect(decide("https://example.itslearning.com.evil.test/x", .anyHTTPS) == .follow(carriesCredentials: false))
        #expect(decide("https://example.itslearning.com:8443/x", .anyHTTPS) == .follow(carriesCredentials: false))
    }

    // MARK: Cookies

    private func header(_ address: String, _ cookies: [HTTPCookie]) -> [String] {
        FixtureCookies.names(in: CookieScope.header(for: url(address), cookies: cookies))
    }

    @Test func cookieHeadersFollowDomainPathAndExpiry() {
        let cookies = [
            FixtureCookies.make("hostOnly", domain: "example.itslearning.com"),
            FixtureCookies.make("shared", domain: ".itslearning.com"),
            FixtureCookies.make("site", domain: ".example.itslearning.com"),
            FixtureCookies.make("scoped", domain: "example.itslearning.com", path: "/files"),
            FixtureCookies.make("expired", domain: "example.itslearning.com", expires: Date(timeIntervalSinceNow: -60)),
            FixtureCookies.make("foreign", domain: "evilitslearning.com"),
            FixtureCookies.make("lookalike", domain: ".example.itslearning.com.evil.test"),
            FixtureCookies.make("idp", domain: "login.itslearning.com"),
        ]
        #expect(header("https://example.itslearning.com/", cookies) == ["hostOnly", "shared", "site"])
        #expect(header("https://EXAMPLE.itslearning.com/", cookies) == ["hostOnly", "shared", "site"])
        #expect(header("https://example.itslearning.com/files/a.pdf", cookies) == ["hostOnly", "shared", "site", "scoped"])
        #expect(header("https://example.itslearning.com/files", cookies) == ["hostOnly", "shared", "site", "scoped"])
        #expect(header("https://example.itslearning.com/filesX", cookies) == ["hostOnly", "shared", "site"])
        #expect(header("https://sub.example.itslearning.com/", cookies) == ["shared", "site"])
        #expect(header("https://resource.itslearning.com/", cookies) == ["shared"])
        #expect(header("https://evilitslearning.com/", cookies) == ["foreign"])
        #expect(header("https://example.itslearning.com.evil.test/", cookies) == ["lookalike"])
        #expect(header("https://itslearning.com.evil.test/", cookies).isEmpty)
        #expect(header("https://login.itslearning.com/", cookies) == ["shared", "idp"])
    }

    @Test func cookieHeadersAreForHTTPSOnly() {
        let cookies = [FixtureCookies.make("a", domain: "example.itslearning.com")]
        #expect(CookieScope.header(for: url("http://example.itslearning.com/"), cookies: cookies) == nil)
        #expect(CookieScope.header(for: url("https://example.itslearning.com/"), cookies: []) == nil)
    }

    /// A path that ends in a slash matches a cookie path that ends in one, as RFC 6265 says.
    @Test func cookiePathsMatchTheEncodedRequestPath() {
        let cookies = [FixtureCookies.make("dir", domain: "example.itslearning.com", path: "/a/"), FixtureCookies.make("space", domain: "example.itslearning.com", path: "/b%20c")]
        #expect(header("https://example.itslearning.com/a/", cookies) == ["dir"])
        #expect(header("https://example.itslearning.com/a", cookies).isEmpty)
        #expect(header("https://example.itslearning.com/b%20c/d", cookies) == ["space"])
    }

    /// A host-only cookie never reaches a subdomain, and an address literal never suffix-matches.
    @Test func hostOnlyCookiesStayOnTheirOwnHost() {
        let parent = FixtureCookies.make("parent", domain: "itslearning.com")
        #expect(!CookieScope.matches(parent, host: "example.itslearning.com"))
        #expect(CookieScope.matches(parent, host: "itslearning.com"))
        #expect(!CookieScope.matches(FixtureCookies.make("ip", domain: ".0.0.1"), host: "127.0.0.1"))
        #expect(!CookieScope.matches(FixtureCookies.make("dot", domain: "."), host: "example.itslearning.com"))
        #expect(CookieScope.filter([parent], forHosts: ["example.itslearning.com"]).isEmpty)
    }
}
