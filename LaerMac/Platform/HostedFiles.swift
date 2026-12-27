import CryptoKit
import Foundation
import LaerCore

/// Bytes fetched into a temporary place, not yet saved.
struct StagedFile: Sendable {
    var file: URL
    var suggestedName: String?
    var contentType: String?
}

/// Fetches a file the institution links to (a message attachment, a file on a page, embedded media).
/// The file must be on an itslearning host; only the institution's origin and the resource host get the
/// website session's cookies; redirects stay on itslearning hosts and drop credentials off the origin.
/// An address on the institution's own origin that doesn't answer with a file is exchanged once for a
/// signed-in link and tried again. Nothing is reported as fetched unless its bytes are on disk.
@MainActor
struct HostedFiles {
    let site: URL
    var network: HostedNetwork = .live
    /// The website session's cookies; nil without a website session.
    let cookies: (@MainActor () async -> [HTTPCookie])?
    /// False once the account, website session or download store that started the fetch has changed.
    let isCurrent: @MainActor () -> Bool
    /// Exchanges an address on the institution's origin for a signed-in link. `key` coalesces repeats.
    let signIn: @MainActor (_ key: String, _ url: URL) async throws -> URL

    /// One attempt, without signing in. Nil when the address is not a hosted file or the answer is not a file.
    /// Throws `CancellationError` and discards any staged bytes if the session changed.
    func fetch(_ url: URL, stagingIn directory: URL = FileManager.default.temporaryDirectory) async throws -> StagedFile? {
        guard ItslearningHosts.isHostedFile(url, site: site) else { return nil }
        try ensureCurrent()
        let redirects = HostedRedirects(scope: .hostedFile(site: site), cookies: .store(acrossOrigins: false))
        let staged: StagedFile?
        if ItslearningHosts.receivesSessionCookies(url, site: site), let cookies {
            let sessionCookies = await cookies()
            try ensureCurrent()
            staged = try await HostedFetch.downloadWithSessionCookies(
                url, sessionCookies: sessionCookies, redirects: redirects, network: network, stagingIn: directory)
        } else {
            staged = try await HostedFetch.download(
                URLRequest(url: url), using: network.downloads, redirects: redirects, stagingIn: directory)
        }
        do {
            try ensureCurrent()
        } catch {
            if let staged { try? FileManager.default.removeItem(at: staged.file) }
            throw error
        }
        return staged
    }

    /// `fetch`, then for an address on the institution's own origin, a signed-in link fetched once more.
    /// Throws `CancellationError` when the account or session changed around the exchange.
    func stage(_ url: URL, stagingIn directory: URL = FileManager.default.temporaryDirectory) async throws -> StagedFile? {
        if let staged = try await fetch(url, stagingIn: directory) { return staged }
        guard ItslearningHosts.isHostedFile(url, site: site), ItslearningHosts.sameOrigin(url, site) else { return nil }
        try ensureCurrent()
        let signed = try await signIn(Self.signInKey(url), url)
        try ensureCurrent()
        return try await fetch(signed, stagingIn: directory)
    }

    func ensureCurrent() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }

    /// Repeated exchanges for the same address share one request. The address is hashed, so the key carries no query.
    static func signInKey(_ url: URL) -> String {
        "hosted-file-sign-in:" + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The URL sessions hosted fetches use. Tests swap in sessions whose protocol answers with synthetic data.
struct HostedNetwork: Sendable {
    /// Carries no account state, so signed links reuse connections across downloads.
    let downloads: URLSession
    /// Pictures: ephemeral, and never stores a cookie a response sets.
    let pictures: URLSession
    private let protocolClasses: [AnyClass]?

    #if DEBUG
    static let live = LiveCopy.isBuild ? FixtureNetwork.session : HostedNetwork(protocolClasses: nil)
    #else
    static let live = HostedNetwork(protocolClasses: nil)
    #endif

    init(protocolClasses: [AnyClass]?) {
        self.protocolClasses = protocolClasses
        let downloads = URLSessionConfiguration.ephemeral
        downloads.httpShouldSetCookies = false
        downloads.httpCookieStorage = nil
        downloads.urlCredentialStorage = nil
        downloads.urlCache = nil
        let pictures = URLSessionConfiguration.ephemeral
        pictures.httpShouldSetCookies = false
        pictures.httpCookieAcceptPolicy = .never
        pictures.urlCache = nil
        pictures.httpMaximumConnectionsPerHost = 4
        if let protocolClasses {
            downloads.protocolClasses = protocolClasses + (downloads.protocolClasses ?? [])
            pictures.protocolClasses = protocolClasses + (pictures.protocolClasses ?? [])
        }
        self.downloads = URLSession(configuration: downloads)
        self.pictures = URLSession(configuration: pictures)
    }

    /// A fresh in-memory configuration for one fetch that holds website cookies.
    func cookieConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }
        return configuration
    }
}

/// Native file requests to the shared resource host use only cookies scoped to that host.
/// The signed viewer can set these during its redirect chain.
enum ResourceFileCookies {
    private static let origin = URL(string: "https://\(ItslearningHosts.resource)")!

    static func usesResourceHost(_ url: URL) -> Bool {
        url.host()?.lowercased() == ItslearningHosts.resource
    }

    static func restrict(_ cookies: [HTTPCookie], for url: URL) -> [HTTPCookie] {
        guard usesResourceHost(url) else { return cookies }
        guard ItslearningHosts.sameOrigin(url, origin) else { return [] }
        return cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            return domain == ItslearningHosts.resource || domain == "." + ItslearningHosts.resource
        }
    }

    static func prepare(_ request: URLRequest, storage: HTTPCookieStorage?) -> URLRequest {
        guard let url = request.url, usesResourceHost(url) else { return request }
        // Automatic selection would also include parent-domain cookies held for the institution.
        var request = request
        request.httpShouldHandleCookies = false
        let cookies = restrict(storage?.cookies(for: url) ?? [], for: url)
        request.setValue(CookieScope.header(for: url, cookies: cookies), forHTTPHeaderField: "Cookie")
        return request
    }

    static func remember(_ response: HTTPURLResponse, in storage: HTTPCookieStorage?) {
        guard let storage, let url = response.url, ItslearningHosts.sameOrigin(url, origin),
              let header = response.value(forHTTPHeaderField: "Set-Cookie") else { return }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url)
        storage.setCookies(restrict(cookies, for: url), for: url, mainDocumentURL: url)
    }
}

/// The one redirect policy for hosted fetches: `ItslearningHosts.redirect` decides, this applies it.
final class HostedRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    enum Cookies: Sendable {
        /// The Cookie header is rebuilt from these on every hop, and only while on the original origin.
        case header([HTTPCookie])
        /// The session's own cookie store chooses. Unless `acrossOrigins`, it stops once a hop leaves the origin.
        case store(acrossOrigins: Bool)
    }

    let scope: ItslearningHosts.RedirectScope
    let cookies: Cookies
    /// Where credentials belong; nil uses each task's original request.
    let original: URL?

    init(scope: ItslearningHosts.RedirectScope, cookies: Cookies, original: URL? = nil) {
        self.scope = scope
        self.cookies = cookies
        self.original = original
    }

    /// The first request. In header mode its Cookie header comes from `cookies` alone.
    func prepare(_ request: URLRequest) -> URLRequest {
        guard case .header(let list) = cookies else { return request }
        var result = request
        result.httpShouldHandleCookies = false
        let header = request.url.flatMap { target -> String? in
            guard original.map({ ItslearningHosts.sameOrigin($0, target) }) ?? true else { return nil }
            return CookieScope.header(for: target, cookies: list)
        }
        result.setValue(header, forHTTPHeaderField: "Cookie")
        return result
    }

    /// The next hop, or nil to stop where the chain is.
    func next(_ request: URLRequest, from original: URL?) -> URLRequest? {
        guard let original, let destination = request.url,
              case .follow(let carries) = ItslearningHosts.redirect(from: original, to: destination, scope: scope)
        else { return nil }
        var next = request
        switch cookies {
        case .header(let list):
            next.httpShouldHandleCookies = false
            next.setValue(carries ? CookieScope.header(for: destination, cookies: list) : nil, forHTTPHeaderField: "Cookie")
        case .store(let acrossOrigins):
            next.httpShouldHandleCookies = carries || acrossOrigins
            if !carries || !next.httpShouldHandleCookies { next.setValue(nil, forHTTPHeaderField: "Cookie") }
        }
        if !carries { next.setValue(nil, forHTTPHeaderField: "Authorization") }
        return next
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard var next = next(request, from: original ?? task.originalRequest?.url) else { return nil }
        if case .store = cookies {
            let storage = session.configuration.httpCookieStorage
            if let source = response.url, ResourceFileCookies.usesResourceHost(source) {
                ResourceFileCookies.remember(response, in: storage)
                // Let the destination select its own cookies after an explicit resource-host header.
                next.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            if next.httpShouldHandleCookies { next = ResourceFileCookies.prepare(next, storage: storage) }
        }
        return next
    }
}

/// The transfers themselves. Every answer is checked: a non-2xx status, or a page where a file was
/// expected (a login form returned with 200 included), is nil rather than a file.
enum HostedFetch {
    static func download(
        _ request: URLRequest, using session: URLSession, redirects: HostedRedirects?,
        stagingIn directory: URL = FileManager.default.temporaryDirectory
    ) async throws -> StagedFile? {
        try Task.checkCancellation()
        let (temporary, response) = try await session.download(for: request, delegate: redirects)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        if (try? DownloadStore.validate(fileAt: temporary, contentType: contentType)) == nil { return nil }
        // A playback directory removed during the download must stay removed.
        let staged = directory.appending(path: UUID().uuidString)
        try FileManager.default.moveItem(at: temporary, to: staged)
        return StagedFile(file: staged, suggestedName: http.suggestedFilename, contentType: contentType)
    }

    /// In a fresh in-memory session holding only the cookies for the file's host, so cookies the chain
    /// sets stay with this fetch.
    static func downloadWithSessionCookies(
        _ url: URL, sessionCookies: [HTTPCookie], redirects: HostedRedirects, network: HostedNetwork = .live,
        stagingIn directory: URL = FileManager.default.temporaryDirectory
    ) async throws -> StagedFile? {
        guard let configuration = cookieStore(for: url, sessionCookies: sessionCookies, network: network) else { return nil }
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let request = ResourceFileCookies.prepare(URLRequest(url: url), storage: configuration.httpCookieStorage)
        return try await download(request, using: session, redirects: redirects, stagingIn: directory)
    }

    /// A fresh in-memory configuration whose cookie store holds only the cookies for `url`'s host.
    static func cookieStore(for url: URL, sessionCookies: [HTTPCookie], network: HostedNetwork) -> URLSessionConfiguration? {
        guard let host = url.host() else { return nil }
        let configuration = network.cookieConfiguration()
        let matching = CookieScope.filter(sessionCookies, forHosts: [host])
        ResourceFileCookies.restrict(matching, for: url).forEach { configuration.httpCookieStorage?.setCookie($0) }
        return configuration
    }

    /// A course file's bytes on the shared session, so connections stay warm. Cookies go in the header,
    /// only on the link's own origin; the file host may be any HTTPS host.
    static func downloadWithCookieHeader(
        _ url: URL, cookies: [HTTPCookie], onPDFPage: FileAcquirer.PDFPageReady?, network: HostedNetwork = .live
    ) async throws -> StagedFile? {
        guard url.host() != nil else { return nil }
        let redirects = courseFileRedirects(url, cookies: cookies)
        let request = redirects.prepare(URLRequest(url: url))
        if let onPDFPage {
            return try await PDFPreviewTransfer.fetch(
                request, using: network.downloads, redirect: { redirects.next($0, from: url) }, onPage: onPDFPage)
        }
        return try await download(request, using: network.downloads, redirects: redirects)
    }

    /// The last try for a course file WebKit found: the website session's cookies for its host in a fresh store.
    /// Its file host may be any HTTPS host; the store gives each host only its own cookies.
    static func courseFileWithSessionCookies(
        _ url: URL, sessionCookies: [HTTPCookie], network: HostedNetwork = .live
    ) async throws -> StagedFile? {
        let redirects = HostedRedirects(scope: .anyHTTPS, cookies: .store(acrossOrigins: true))
        return try await downloadWithSessionCookies(url, sessionCookies: sessionCookies, redirects: redirects, network: network)
    }

    static func courseFileRedirects(_ link: URL, cookies: [HTTPCookie]) -> HostedRedirects {
        HostedRedirects(scope: .anyHTTPS, cookies: .header(ResourceFileCookies.restrict(cookies, for: link)), original: link)
    }

    /// Where a course file's download link leads, from the response headers only; the body is not read.
    static func finalAddress(of link: URL, cookies: [HTTPCookie], network: HostedNetwork = .live) async -> HTTPURLResponse? {
        let redirects = courseFileRedirects(link, cookies: cookies)
        guard let (bytes, response) = try? await network.downloads.bytes(
            for: redirects.prepare(URLRequest(url: link)), delegate: redirects) else { return nil }
        bytes.task.cancel()
        return response as? HTTPURLResponse
    }

    /// A small picture body, at most `maxBytes`. Cookies and `authorization` go only to the picture's
    /// own origin; nil when `accepts` refuses the response or anything fails.
    static func picture(
        _ url: URL, cookies: [HTTPCookie], authorization: String? = nil, scope: ItslearningHosts.RedirectScope,
        maxBytes: Int, network: HostedNetwork = .live, accepts: @escaping @Sendable (HTTPURLResponse) -> Bool
    ) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let redirects = HostedRedirects(scope: scope, cookies: .header(ResourceFileCookies.restrict(cookies, for: url)), original: url)
        var request = redirects.prepare(URLRequest(url: url, timeoutInterval: 15))
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return await PictureTransfer.fetch(request, using: network.pictures, redirects: redirects,
                                           maxBytes: maxBytes, accepts: accepts)
    }
}

/// Collects a picture body in the chunks the network delivers, rather than one awaited byte at a time,
/// and stops the task as soon as the response is refused or the body passes `maxBytes`.
/// A whole-body `URLSession.data(for:)` would not do: a body without a length would be read in full first.
private final class PictureTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let redirects: HostedRedirects
    private let maxBytes: Int
    private let accepts: @Sendable (HTTPURLResponse) -> Bool
    private let lock = NSLock()
    private var data = Data()
    /// A response passed `accepts`; without one, completion is a failure, never an empty picture.
    private var accepted = false
    private var finished = false
    private var continuation: CheckedContinuation<Data?, Never>?

    private init(redirects: HostedRedirects, maxBytes: Int, accepts: @escaping @Sendable (HTTPURLResponse) -> Bool) {
        self.redirects = redirects
        self.maxBytes = max(0, maxBytes)
        self.accepts = accepts
    }

    static func fetch(
        _ request: URLRequest, using session: URLSession, redirects: HostedRedirects,
        maxBytes: Int, accepts: @escaping @Sendable (HTTPURLResponse) -> Bool
    ) async -> Data? {
        let transfer = PictureTransfer(redirects: redirects, maxBytes: maxBytes, accepts: accepts)
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard transfer.start(continuation, task: task) else { return continuation.resume(returning: nil) }
                task.resume()
            }
        } onCancel: {
            transfer.finish(nil)
            task.cancel()
        }
    }

    /// False when cancellation already finished the transfer, so the task never starts. The delegate is set
    /// under the lock, so cancellation (which finishes before cancelling the task) never races its assignment.
    private func start(_ continuation: CheckedContinuation<Data?, Never>, task: URLSessionDataTask) -> Bool {
        lock.withLock {
            guard !finished else { return false }
            self.continuation = continuation
            task.delegate = self
            return true
        }
    }

    /// Resumes the caller once; later calls do nothing.
    private func finish(_ result: Data?) {
        let continuation: CheckedContinuation<Data?, Never>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            data = Data()
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: result)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        await redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse, accepts(http) else {
            finish(nil)
            return .cancel
        }
        let proceeds: Bool = lock.withLock {
            guard !finished else { return false }
            accepted = true
            if http.expectedContentLength > 0 { data.reserveCapacity(Int(min(http.expectedContentLength, Int64(maxBytes)))) }
            return true
        }
        return proceeds ? .allow : .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let fits: Bool = lock.withLock {
            guard !finished, chunk.count <= maxBytes - data.count else { return false }
            data.append(chunk)
            return true
        }
        guard !fits else { return }
        finish(nil)
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Data? = lock.withLock { error == nil && accepted && !finished ? data : nil }
        finish(result)
    }
}
