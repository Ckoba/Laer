import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// How each hosted fetch applies the one redirect policy to cookies and tokens. The rules themselves are
/// in LaerCore's `ItslearningHostsTests`. Every host is synthetic; the look-alikes stand in for hostile servers.
@MainActor
struct HostedFileRulesTests {
    private static let site = URL(string: "https://example.itslearning.com")!

    /// Addresses no rule may trust, whatever it is for.
    static let hostile = [
        "http://example.itslearning.com/file",
        "http://resource.itslearning.com/file",
        "https://example.itslearning.com:8443/file",
        "https://resource.itslearning.com:8443/file",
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
    ]

    // MARK: Redirects

    /// Attachments and media: only itslearning hosts; credentials stay on the original origin.
    @Test func attachmentRedirectsStayOnItslearningHostsAndDropCredentialsAcrossOrigins() async {
        let delegate = attachmentRedirects()
        let original = "https://example.itslearning.com/file"
        let same = await redirect(delegate, from: original, to: "https://example.itslearning.com/next")
        #expect(same?.value(forHTTPHeaderField: "Cookie") == "a=b")
        #expect(same?.httpShouldHandleCookies == true)
        let resource = await redirect(delegate, from: original, to: "https://resource.itslearning.com/next")
        #expect(resource?.url?.host() == "resource.itslearning.com")
        #expect(resource?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(resource?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(resource?.httpShouldHandleCookies == false)
        for target in Self.hostile + ["https://cdn.example.net/file"] {
            #expect(await redirect(delegate, from: original, to: target) == nil, "\(target)")
        }
    }

    /// The native file-link chain signs in on the resource host with cookies scoped to that host.
    @Test func fileLinkChainKeepsEachHostsStoredCookiesOnItslearningHosts() async {
        let chain = hop(HostedRedirects(scope: .hostedFile(site: Self.site), cookies: .store(acrossOrigins: true)))
        let original = "https://example.itslearning.com/LoginSSO.aspx"
        let resource = await redirect(chain, from: original, to: "https://resource.itslearning.com/file", storedCookies: [
            FixtureCookies.make("site", domain: "example.itslearning.com"),
            FixtureCookies.make("shared", domain: ".itslearning.com"),
            FixtureCookies.make("file", domain: "resource.itslearning.com"),
        ])
        #expect(resource?.httpShouldHandleCookies == false)
        #expect(resource?.value(forHTTPHeaderField: "Cookie") == "file=v")
        #expect(resource?.value(forHTTPHeaderField: "Authorization") == nil)
        for target in Self.hostile + ["https://cdn.example.net/file"] {
            #expect(await redirect(chain, from: original, to: target) == nil, "\(target)")
        }
        let element = hop(HostedRedirects(scope: .never, cookies: .store(acrossOrigins: false)))
        #expect(await redirect(element, from: original, to: "https://example.itslearning.com/next") == nil)
    }

    @Test func fileLinkChainKeepsACookieSetByTheResourceHost() async {
        let chain = hop(HostedRedirects(scope: .hostedFile(site: Self.site), cookies: .store(acrossOrigins: true)))
        let next = await redirect(chain, from: "https://resource.itslearning.com/SignIn",
                                  to: "https://resource.itslearning.com/File/View.aspx",
                                  responseCookie: "file=v; Path=/; Secure; HttpOnly")
        #expect(next?.value(forHTTPHeaderField: "Cookie") == "file=v")
    }

    /// Course files: any HTTPS host, cookies reselected only on the link's own origin.
    @Test func courseFileRedirectsReselectCookiesOnlyOnTheLinksOrigin() async {
        let link = "https://resource.itslearning.com/download"
        let (first, delegate) = courseFileRedirects(link: link, cookies: [
            FixtureCookies.make("shared", domain: ".itslearning.com"),
            FixtureCookies.make("file", domain: "resource.itslearning.com"),
            FixtureCookies.make("old", domain: "resource.itslearning.com", expires: Date(timeIntervalSinceNow: -1)),
        ])
        #expect(first.value(forHTTPHeaderField: "Cookie") == "file=v")
        #expect(first.httpShouldHandleCookies == false)
        let same = await redirect(delegate, from: link, to: "https://resource.itslearning.com/bytes")
        #expect(same?.value(forHTTPHeaderField: "Cookie") == "file=v")
        let foreign = await redirect(delegate, from: link, to: "https://files.example.net/bytes")
        #expect(foreign?.url?.host() == "files.example.net")
        #expect(foreign?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(foreign?.value(forHTTPHeaderField: "Authorization") == nil)
        for target in [
            "http://resource.itslearning.com/bytes", "https://user@resource.itslearning.com/bytes",
            "https://a:b@files.example.net/bytes", "ftp://resource.itslearning.com/bytes",
        ] {
            #expect(await redirect(delegate, from: link, to: target) == nil, "\(target)")
        }
    }

    /// Avatars follow any HTTPS host without credentials; course images stay on the origin.
    @Test func pictureRedirectsKeepCredentialsOnlyOnTheOrigin() async {
        let original = "https://example.itslearning.com/p.png"
        let any = pictureRedirects(sameOriginOnly: false)
        let same = await redirect(any, from: original, to: "https://example.itslearning.com/q.png")
        #expect(same?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
        let foreign = await redirect(any, from: original, to: "https://pictures.example.net/p.png")
        #expect(foreign?.url?.host() == "pictures.example.net")
        #expect(foreign?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(foreign?.value(forHTTPHeaderField: "Authorization") == nil)
        for target in ["http://example.itslearning.com/p.png", "https://u@example.itslearning.com/p.png"] {
            #expect(await redirect(any, from: original, to: target) == nil, "\(target)")
        }

        let origin = pictureRedirects(sameOriginOnly: true)
        let kept = await redirect(origin, from: original, to: "https://example.itslearning.com/q.png")
        #expect(kept?.value(forHTTPHeaderField: "Cookie") == "pic=v")
        #expect(kept?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
        for target in ["https://resource.itslearning.com/p.png", "https://pictures.example.net/p.png"] {
            #expect(await redirect(origin, from: original, to: target) == nil, "\(target)")
        }
    }

    // MARK: Helpers bound to the current rules

    private func attachmentRedirects() -> Hop {
        hop(HostedRedirects(scope: .hostedFile(site: Self.site), cookies: .store(acrossOrigins: false)))
    }

    private func hop(_ delegate: HostedRedirects) -> Hop {
        { await delegate.urlSession($0, task: $1, willPerformHTTPRedirection: $2, newRequest: $3) }
    }

    private func courseFileRedirects(link: String, cookies: [HTTPCookie]) -> (first: URLRequest, hop: Hop) {
        let delegate = HostedFetch.courseFileRedirects(URL(string: link)!, cookies: cookies)
        return (delegate.prepare(URLRequest(url: URL(string: link)!)), hop(delegate))
    }

    private func pictureRedirects(sameOriginOnly: Bool) -> Hop {
        hop(HostedRedirects(scope: sameOriginOnly ? .sameOrigin : .anyHTTPS,
                            cookies: .header([FixtureCookies.make("pic", domain: "example.itslearning.com")])))
    }

    /// Asks the delegate about one hop of a request that carried a cookie and a token.
    private func redirect(_ delegate: Hop, from original: String, to target: String,
                          storedCookies: [HTTPCookie] = [], responseCookie: String? = nil) async -> URLRequest? {
        let configuration = URLSessionConfiguration.ephemeral
        storedCookies.forEach { configuration.httpCookieStorage?.setCookie($0) }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var first = URLRequest(url: URL(string: original)!)
        first.setValue("a=b", forHTTPHeaderField: "Cookie")
        first.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
        let task = session.dataTask(with: first)
        guard let next = URL(string: target) else { return nil }
        var request = URLRequest(url: next)
        request.setValue("a=b", forHTTPHeaderField: "Cookie")
        request.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
        var headers = ["Location": target]
        headers["Set-Cookie"] = responseCookie
        let response = HTTPURLResponse(url: first.url!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: headers)!
        return await delegate(session, task, response, request)
    }

    typealias Hop = (URLSession, URLSessionTask, HTTPURLResponse, URLRequest) async -> URLRequest?
}
