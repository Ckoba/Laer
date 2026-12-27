import Foundation
import Testing
@testable import LaerCore

@Suite struct PKCETests {
    @Test func matchesRFC7636AppendixB() {
        let pair = OAuthPKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pair.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(OAuthPKCE.method == "S256")
    }

    @Test func generatedPairsAreRandomBase64URL() throws {
        let first = try OAuthPKCE()
        let second = try OAuthPKCE()
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        #expect(first.verifier.count == 43)
        #expect(first.challenge.count == 43)
        #expect(first.verifier.allSatisfy(alphabet.contains))
        #expect(first.challenge.allSatisfy(alphabet.contains))
        #expect(first.verifier != second.verifier)
        #expect(first.challenge == OAuthPKCE.challenge(for: first.verifier))
    }

    @Test func authorizeURLCarriesChallengeOnlyWhenAsked() throws {
        let site = Site(shortName: "example", title: "Example", baseURL: URL(string: "https://example.itslearning.com")!, customerId: 1)
        let pair = OAuthPKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let with = try #require(OAuthClient.authorizeURL(site: site, state: "s1", pkce: pair))
        let items = URLComponents(url: with, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "code_challenge" }?.value == pair.challenge)
        #expect(items.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(!items.contains { $0.name == "code_verifier" })

        let without = try #require(OAuthClient.authorizeURL(site: site, state: "s1"))
        #expect(!(without.query ?? "").contains("code_challenge"))
    }
}

@Suite struct OAuthCallbackTests {
    private func parse(_ text: String, state: String = "abc") -> Result<String, OAuthCallbackError> {
        Result { () throws(OAuthCallbackError) -> String in
            try OAuthClient.parseCallback(URL(string: text)!, expectedState: state)
        }
    }

    @Test func acceptsExactCallback() {
        #expect(parse("itsl-itslearning://login?code=c1&state=abc") == .success("c1"))
        #expect(parse("itsl-itslearning://login/?state=abc&code=c1") == .success("c1"))
        #expect(OAuthClient.code(fromRedirect: URL(string: "itsl-itslearning://login?code=c1&state=abc")!, expectedState: "abc") == "c1")
    }

    @Test func rejectsOtherSchemesHostsAndPaths() {
        #expect(parse("https://login?code=c1&state=abc") == .failure(.notCallback))
        #expect(parse("itsl-itslearning://evil?code=c1&state=abc") == .failure(.notCallback))
        #expect(parse("itsl-itslearning://login.example.itslearning.com?code=c1&state=abc") == .failure(.notCallback))
        #expect(parse("itsl-itslearning://login/other?code=c1&state=abc") == .failure(.notCallback))
        #expect(parse("itsl-itslearning://user@login?code=c1&state=abc") == .failure(.notCallback))
        #expect(parse("itsl-itslearning://login:8080?code=c1&state=abc") == .failure(.notCallback))
    }

    @Test func rejectsDuplicateParameters() {
        #expect(parse("itsl-itslearning://login?code=c1&code=c2&state=abc") == .failure(.duplicateParameter))
        #expect(parse("itsl-itslearning://login?code=c1&state=abc&state=abc") == .failure(.duplicateParameter))
    }

    @Test func rejectsWrongOrMissingState() {
        #expect(parse("itsl-itslearning://login?code=c1&state=abd") == .failure(.stateMismatch))
        #expect(parse("itsl-itslearning://login?code=c1") == .failure(.stateMismatch))
        #expect(parse("itsl-itslearning://login?code=c1&state=abc", state: "") == .failure(.stateMismatch))
        #expect(OAuthClient.code(fromRedirect: URL(string: "itsl-itslearning://login?code=c1&state=x")!, expectedState: "abc") == nil)
    }

    @Test func rejectsMissingCodeAndErrors() {
        #expect(parse("itsl-itslearning://login?state=abc") == .failure(.missingCode))
        #expect(parse("itsl-itslearning://login?code=&state=abc") == .failure(.missingCode))
        #expect(parse("itsl-itslearning://login?error=access_denied&state=abc") == .failure(.denied))
    }
}

/// Serves canned responses for `example.itslearning.com` and records every URL asked for.
final class RedirectingProtocol: URLProtocol, @unchecked Sendable {
    static let assignmentFilePath = "/restapi/personal/assignments/70/files/1/v1"
    nonisolated(unsafe) private static var requested: [String: [URL]] = [:]
    private static let lock = NSLock()

    static func requests(tag: String) -> [URL] { lock.withLock { requested[tag] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let tag = request.value(forHTTPHeaderField: "X-Test-Tag") ?? url.host() ?? ""
        Self.lock.withLock { Self.requested[tag, default: []].append(url) }
        if url.path == Self.assignmentFilePath {
            let location = "/file/11?key=fixture"
            let target = URL(string: location, relativeTo: url)!.absoluteURL
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": location])!
            var redirected = URLRequest(url: target)
            redirected.setValue(tag, forHTTPHeaderField: "X-Test-Tag")
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else if url.path.hasSuffix("oauth2/token") || url.path == "/restapi/personal/notifications/v2" {
            let target = url.path.hasSuffix("oauth2/token")
                ? URL(string: "https://attacker.example.com/collect")!
                : url.deletingLastPathComponent().appending(path: "redirected")
            let status = url.path.hasSuffix("oauth2/token") ? 307 : 303
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            var redirected = URLRequest(url: target)
            redirected.httpMethod = status == 303 ? "GET" : request.httpMethod
            redirected.setValue(tag, forHTTPHeaderField: "X-Test-Tag")
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"access_token":"a","refresh_token":"r","expires_in":60}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite struct OAuthTransportTests {
    @Test func tokenClientNeverFollowsRedirects() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        let tag = UUID().uuidString
        configuration.httpAdditionalHeaders = ["X-Test-Tag": tag]
        let client = OAuthTokenClient(
            baseURL: URL(string: "https://example.itslearning.com")!,
            session: OAuthTokenClient.makeSession(configuration: configuration))
        await #expect(throws: (any Error).self) {
            _ = try await client.exchange(code: "synthetic-code", pkceVerifier: "synthetic-verifier")
        }
        let requested = RedirectingProtocol.requests(tag: tag)
        #expect(requested.count == 1)
        #expect(requested.allSatisfy { $0.host() == "example.itslearning.com" })
    }

    @Test func bearerWriteDoesNotFollowSameOriginRedirect() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        let tag = UUID().uuidString
        configuration.httpAdditionalHeaders = ["X-Test-Tag": tag]
        let box = TokenBox(tokens: OAuthTokens(accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture))
        let transport = BearerTransport(
            baseURL: URL(string: "https://example.itslearning.com")!, box: box, configuration: configuration)
        let request = WriteRequest(
            method: .post, path: "/restapi/personal/notifications/v2",
            body: .json(Data("[]".utf8)), routeTemplate: "notifications/v2")
        let response = try await transport.sendWrite(request)
        #expect(response.status == 303)
        do {
            _ = try response.validatedWrite()
            Issue.record("The redirect did not confirm the write.")
        } catch {
            #expect(ItslearningWriter.failureMessage(for: error) ==
                "Laer couldn't confirm whether this went through. Check on the website before trying again.")
        }
        #expect(RedirectingProtocol.requests(tag: tag).map(\.path) == [request.path])
    }

    @Test func assignmentFileLookupReturnsTheRedirectWithoutFollowingIt() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        let tag = UUID().uuidString
        configuration.httpAdditionalHeaders = ["X-Test-Tag": tag]
        let box = TokenBox(tokens: OAuthTokens(accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture))
        let transport = BearerTransport(
            baseURL: URL(string: "https://example.itslearning.com")!, box: box, configuration: configuration)
        let client = ItslearningClient(transport: transport)

        #expect(try await client.assignmentFileURL(elementId: 70, fileId: 1) ==
            URL(string: "https://example.itslearning.com/file/11?key=fixture"))
        #expect(RedirectingProtocol.requests(tag: tag).map(\.path) == [RedirectingProtocol.assignmentFilePath])
    }

    @Test func bearerRedirectsCompareSchemeHostAndPort() {
        let base = URL(string: "https://example.itslearning.com/restapi/x")!
        #expect(SameOriginPortRedirects.isSameOrigin(base, URL(string: "https://EXAMPLE.itslearning.com/y")!))
        #expect(SameOriginPortRedirects.isSameOrigin(base, URL(string: "https://example.itslearning.com:443/y")!))
        #expect(!SameOriginPortRedirects.isSameOrigin(base, URL(string: "https://example.itslearning.com:8443/y")!))
        #expect(!SameOriginPortRedirects.isSameOrigin(base, URL(string: "http://example.itslearning.com/y")!))
        #expect(!SameOriginPortRedirects.isSameOrigin(base, URL(string: "https://other.itslearning.com/y")!))
    }
}

@Suite struct DownloadOpeningTests {
    @Test(arguments: ["dmg", "jar", "mobileconfig", "webarchive", "svg", "html", "htm", "app", "pkg", "command", "sh", "zip", "exe", "terminal", "webloc", ""])
    func unsafeFormatsAreNotOpenedDirectly(ext: String) {
        #expect(!DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: ext))
    }

    @Test(arguments: ["pdf", "PDF", "docx", "pptx", "xlsx", "doc", "key", "pages", "odt", "txt", "md", "csv", "json", "png", "jpg", "heic", "mp3", "mp4", "mov"])
    func documentAndMediaFormatsOpenDirectly(ext: String) {
        #expect(DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: ext))
    }
}

@Suite struct DownloadQuotaTests {
    let pdf = Data(repeating: 0x25, count: 100)

    private func commit(_ store: DownloadStore, root: URL, key: String, at seconds: TimeInterval, prefetched: Bool) async throws -> LocalAsset {
        try await store.commit(
            stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: key, suggestedName: "\(key).pdf",
            contentType: "application/pdf", at: Date(timeIntervalSince1970: seconds), isAutoPrefetched: prefetched)
    }

    @Test func legacyManifestDecodesAsPersonSaved() throws {
        let json = #"{"id":"r1","relativePath":"a.pdf","displayName":"a.pdf","byteCount":3,"downloadedAt":0}"#
        let asset = try JSONDecoder().decode(LocalAsset.self, from: Data(json.utf8))
        #expect(asset.isAutoPrefetched == false)
        #expect(asset.contentType == nil)
    }

    @Test func evictsOldestPrefetchedAndKeepsSavedFiles() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let saved = try await commit(store, root: root, key: "saved", at: 1, prefetched: false)
        let oldest = try await commit(store, root: root, key: "old", at: 2, prefetched: true)
        _ = try await commit(store, root: root, key: "mid", at: 3, prefetched: true)
        _ = try await commit(store, root: root, key: "new", at: 4, prefetched: true)

        // The coming lectures' own files stay, even over the limit.
        #expect(try await store.evictAutoPrefetchedIfNeeded(maxBytes: 0, keeping: ["old", "mid", "new"]).isEmpty)
        #expect(try await store.evictAutoPrefetchedIfNeeded(maxBytes: 200, keeping: ["old", "mid"]) == ["new"])
        _ = try await commit(store, root: root, key: "new", at: 4, prefetched: true)

        let evicted = try await store.evictAutoPrefetchedIfNeeded(maxBytes: 200)
        #expect(evicted == ["old"])
        #expect(await store.asset(for: "old") == nil)
        #expect(!FileManager.default.fileExists(atPath: await store.fileURL(for: oldest).path))
        #expect(await store.asset(for: "mid") != nil)
        #expect(await store.asset(for: "new") != nil)

        let rest = try await store.evictAutoPrefetchedIfNeeded(maxBytes: 0)
        #expect(Set(rest) == ["mid", "new"])
        #expect(await store.asset(for: "saved") == saved)
        #expect(FileManager.default.fileExists(atPath: await store.fileURL(for: saved).path))

        let reopened = DownloadStore(rootDirectory: root, accountKey: "a")
        #expect(await reopened.allAssets().map(\.id) == ["saved"])
    }

    @Test func savedFilesStaySavedAcrossPrefetchedRevisions() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        _ = try await commit(store, root: root, key: "r1", at: 1, prefetched: false)
        let newer = try await commit(store, root: root, key: "r1", at: 2, prefetched: true)
        #expect(newer.isAutoPrefetched == false)
        #expect(try await store.evictAutoPrefetchedIfNeeded(maxBytes: 0).isEmpty)

        _ = try await commit(store, root: root, key: "r2", at: 3, prefetched: true)
        try await store.markKept(resourceKey: "r2")
        #expect(try await store.evictAutoPrefetchedIfNeeded(maxBytes: 0).isEmpty)
        #expect(await store.asset(for: "r2")?.isAutoPrefetched == false)
    }

    @Test func removeAllDeletesEveryFileAndManifest() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let first = try await commit(store, root: root, key: "r1", at: 1, prefetched: false)
        _ = try await commit(store, root: root, key: "r2", at: 2, prefetched: true)

        try await store.removeAllDownloadedFiles()
        #expect(await store.allAssets().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: await store.fileURL(for: first).path))
        let reopened = DownloadStore(rootDirectory: root, accountKey: "a")
        #expect(await reopened.allAssets().isEmpty)

        // The store keeps working afterwards.
        _ = try await commit(store, root: root, key: "r3", at: 3, prefetched: false)
        #expect(await store.asset(for: "r3") != nil)
    }
}

@Suite struct PublicLookupPrivacyTests {
    @Test func lookupDisablesCookiesWithAMatchingStoredCookie() async throws {
        let host = URL(string: "https://example.itslearning.com")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LookupCookieProtocol.self]
        let cookie = try #require(HTTPCookie(properties: [
            .name: "fixture", .value: "v", .domain: "example.itslearning.com", .path: "/", .secure: "TRUE",
        ]))
        let storage = try #require(configuration.httpCookieStorage)
        storage.setCookie(cookie)
        try #require(storage.cookies(for: host)?.contains(cookie) == true)

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let transport = PublicLookupTransport(host: host, session: session)
        let response = try await transport.send(ReadRequest(path: "/restapi/sites/all/v1", routeTemplate: "sites/all/v1"))
        #expect(response.status == 200)
    }
}

private final class LookupCookieProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let hasCookies = request.httpShouldHandleCookies || request.value(forHTTPHeaderField: "Cookie") != nil
        let response = HTTPURLResponse(url: request.url!, statusCode: hasCookies ? 400 : 200,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Answers 429 with the Retry-After value in the request's query.
private final class ThrottlingProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1",
                                       headerFields: ["Retry-After": items?.first?.value ?? ""])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite struct RetryAfterTests {
    /// HTTP allows seconds or a date.
    @Test func secondsAndDatesAreRead() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ThrottlingProtocol.self]
        let transport = BearerTransport(
            baseURL: URL(string: "https://example.itslearning.com")!,
            box: TokenBox(tokens: OAuthTokens(accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture)),
            configuration: configuration)
        func wait(_ header: String) async throws -> TimeInterval? {
            try await transport.send(ReadRequest(path: "/a", query: [URLQueryItem(name: "after", value: header)], routeTemplate: "a")).retryAfter
        }
        #expect(try await wait("30") == 30)
        #expect(try await wait("soon") == nil)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let later = try #require(try await wait(formatter.string(from: Date().addingTimeInterval(600))))
        #expect((540...600).contains(later))
        #expect(try await wait("Sat, 03 Jan 2026 12:00:00 GMT") == 0)
    }
}

@Suite struct SSOTicketPrivacyTests {
    @Test func bearerTransportNeverCachesASignedLink() async throws {
        let host = URL(string: "https://example.itslearning.com")!
        let target = host.appending(path: "robots.txt")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CacheableSSOProtocol.self]
        let cache = try #require(configuration.urlCache)
        let tokens = OAuthTokens(accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture)
        let transport = BearerTransport(baseURL: host, box: TokenBox(tokens: tokens), configuration: configuration)
        let client = ItslearningClient(transport: transport)
        #expect(try await client.ssoURL(for: target) == CacheableSSOProtocol.signedLink)

        var endpoint = URLComponents(url: host.appending(path: "restapi/personal/sso/url/v1"), resolvingAgainstBaseURL: false)!
        endpoint.queryItems = [URLQueryItem(name: "url", value: target.absoluteString)]
        var request = URLRequest(url: try #require(endpoint.url))
        request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        #expect(cache.cachedResponse(for: request) == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }
}

private final class CacheableSSOProtocol: URLProtocol, @unchecked Sendable {
    static let signedLink = URL(string: "https://example.itslearning.com/robots.txt?ticket=fixture")!

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json", "Cache-Control": "public, max-age=60"])!
        let body = Data(#"{"Url":"\#(Self.signedLink.absoluteString)"}"#.utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
