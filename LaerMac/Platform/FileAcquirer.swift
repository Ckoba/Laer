import Foundation
import LaerCore
import WebKit

enum FileAcquirerError: Error {
    case websiteOnly
}

/// Resolves a material's actual bytes through its signed-in viewer page. The viewer names the
/// real file URL. Metadata is not a file, so a viewer page is never reported as a download.
@MainActor
final class FileAcquirer: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    typealias PDFPageReady = @MainActor @Sendable (Data) -> Void

    typealias Staged = StagedFile

    /// Resolver and links live as long as the website session and are cleared when it ends.
    @MainActor
    final class Lookup {
        struct Link {
            var url: URL
            /// Present for plain HTTP links, scoped to the link's host.
            var cookies: [HTTPCookie]?
            var byteCount: Int64? = nil
        }

        private static let linkLifetime: Duration = .seconds(600)
        private var links: [String: (link: Link, foundAt: ContinuousClock.Instant)] = [:]
        private var client: NativeFileLink.Client?
        fileprivate var standbyResolver: Task<WKWebView, Never>?

        func resolvedLink(for key: String) -> Link? {
            guard let entry = links[key] else { return nil }
            guard ContinuousClock.now - entry.foundAt < Self.linkLifetime else {
                links[key] = nil
                return nil
            }
            return entry.link
        }

        fileprivate func takeLink(for key: String) -> Link? {
            defer { links[key] = nil }
            return resolvedLink(for: key)
        }

        fileprivate func storeLink(_ link: Link, for key: String) {
            links[key] = (link, ContinuousClock.now)
        }

        fileprivate func nativeClient(origin: URL) -> NativeFileLink.Client {
            if let client { return client }
            let client = NativeFileLink.Client(origin: origin)
            self.client = client
            return client
        }

        func invalidate() {
            links = [:]
            client?.invalidate()
            client = nil
            standbyResolver?.cancel()
            standbyResolver = nil
        }
    }

    static let playbackStagingDirectoryName = "LaerPlayback"

    /// Apart from the page's own scripts.
    private static let world = WKContentWorld.world(name: "LaerFileResolver")
    private static let script = """
    (function() {
        const find = () => {
            const here = new URL(location.href);
            const direct = here.searchParams.get('FileDownloadUrl');
            if (direct) { return new URL(direct, location.href).href; }
            for (const a of document.querySelectorAll('a[href]')) {
                if (/download/i.test(a.href) && !/PdfViewer/i.test(a.href)) { return a.href; }
            }
            for (const f of document.querySelectorAll('form[action]')) {
                if (/download/i.test(f.action)) { return f.action; }
            }
            return null;
        };
        let reportedURL = null;
        const report = () => {
            const url = find();
            if (url && url !== reportedURL) {
                reportedURL = url;
                window.webkit.messageHandlers.file.postMessage(url);
            }
        };
        // Some viewers add the download control after the page finishes loading.
        new MutationObserver(report).observe(document, {
            subtree: true, childList: true, attributes: true, attributeFilter: ['href', 'action']
        });
        report();
        setTimeout(report, 1000);
        setTimeout(report, 3000);
    })();
    """

    private let session: WebSession
    private let client: ItslearningClient
    private let onPDFPage: PDFPageReady?
    private weak var resolverView: WKWebView?
    private var resolverNavigation: WKNavigation?
    var usingExistingSession = false
    /// The resolver web view was sent to the website's sign-in page, so the session has ended.
    private(set) var sawSignInPage = false
    private var waiting: CheckedContinuation<URL?, Never>?
    private static var blockList: WKContentRuleList?

    init(session: WebSession, client: ItslearningClient, onPDFPage: PDFPageReady? = nil) {
        self.session = session
        self.client = client
        self.onPDFPage = onPDFPage
    }

    static func canAttempt(_ resource: Resource) -> Bool {
        FileOpen.Classification(resource).canAcquire
    }

    func acquire(_ resource: Resource, after lookup: Task<Bool, Never>? = nil) async throws -> Staged {
        // If a lookup just ran the same chain and found nothing, sign in instead of repeating it.
        let tryExistingSession: Bool
        if let lookup {
            let revision = session.fileSessionRevision
            let finished = await lookup.value
            tryExistingSession = !finished || session.fileLookup.resolvedLink(for: resource.id) != nil
                || session.fileSessionRevision != revision
        } else {
            tryExistingSession = true
        }
        guard Self.canAttempt(resource),
              let element = Self.elementURL(for: resource, on: session.site) else { throw FileAcquirerError.websiteOnly }
        let revision = session.fileSessionRevision

        // A link found while the pointer rested on the row leaves only the bytes to fetch.
        if let ahead = session.fileLookup.takeLink(for: resource.id) {
            Perf.mark("file link resolved ahead")
            if let staged = try await fetchCourseFile(ahead.url, cookies: ahead.cookies) { return staged }
        }

        if session.hasFileSession, !tryExistingSession {
            session.invalidateFileSession(ifCurrent: revision)
        } else if session.hasFileSession {
            let staged = try await Self.acquireInExistingSession {
                // Plain HTTP off the main thread first.
                guard let found = await resolveNatively(element, elementId: resource.elementId),
                      session.fileSessionRevision == revision else { return nil }
                return try await fetchCourseFile(found.link, cookies: found.cookies)
            } webKit: {
                try await resolveInWebKit(
                    element, elementId: resource.elementId, revision: revision, use: { try await fetchCourseFile($0) }
                )
            }
            if let staged { return staged }
            session.invalidateFileSession(ifCurrent: revision)
        }

        let signedRevision = session.fileSessionRevision
        guard let url = try await signedFileURL(for: element),
              let staged = try await fetchCourseFile(url) else { throw FileAcquirerError.websiteOnly }
        session.noteFileSession(ifCurrent: signedRevision)
        return staged
    }

    static func acquireInExistingSession(
        native: () async throws -> Staged?, webKit: () async throws -> Staged?
    ) async throws -> Staged? {
        if let staged = try await native() { return staged }
        return try await webKit()
    }

    static func canResolveAhead(_ resource: Resource, in session: WebSession) -> Bool {
        canAttempt(resource) && session.hasFileSession && session.fileLookup.resolvedLink(for: resource.id) == nil
    }

    /// Finds the download link without fetching the file, so a click right after only moves bytes.
    /// Works only inside an existing website session and never signs in. The link stays in memory.
    /// True when the whole chain ran uncancelled, whether or not it found a link. A lookup that lands on
    /// the sign-in page ends the file session, so the next click signs in straight away.
    @discardableResult
    func resolveAhead(_ resource: Resource, readsWebKitFileHeaders: Bool = false) async -> Bool {
        guard Self.canResolveAhead(resource, in: session),
              let element = Self.elementURL(for: resource, on: session.site) else { return false }
        let revision = session.fileSessionRevision
        if let found = await resolveNatively(element, elementId: resource.elementId) {
            // Following the link to the file's host now leaves one request for the click, on a warm connection.
            let target = await Self.followToFile(found.link, cookies: found.cookies, origin: session.site.baseURL)
            guard !Task.isCancelled else { return false }
            if session.fileSessionRevision == revision {
                session.fileLookup.storeLink(target ?? .init(url: found.link, cookies: found.cookies), for: resource.id)
            }
            Perf.mark("file link resolved ahead of click")
            return true
        }
        let link = try? await resolveInWebKit(element, elementId: resource.elementId, revision: revision, use: { $0 })
        guard !Task.isCancelled else { return false }
        guard let link else {
            if sawSignInPage { session.invalidateFileSession(ifCurrent: revision) }
            return true
        }
        let target = readsWebKitFileHeaders ? await fileHeaders(at: link) : nil
        if !Task.isCancelled, session.fileSessionRevision == revision {
            session.fileLookup.storeLink(target ?? .init(url: link, cookies: nil), for: resource.id)
        }
        Perf.mark("file link resolved ahead of click")
        return true
    }

    /// The batch preview reads response headers and caches the resolved link for a confirmed save.
    func estimatedSize(_ resource: Resource) async -> Int64? {
        guard !Task.isCancelled else { return nil }
        let revision = session.fileSessionRevision
        if let link = session.fileLookup.resolvedLink(for: resource.id) {
            if let count = link.byteCount { return count }
            let target = await fileHeaders(at: link.url, cookies: link.cookies)
            if let target, !Task.isCancelled, session.fileSessionRevision == revision {
                session.fileLookup.storeLink(target, for: resource.id)
                return target.byteCount
            }
            return nil
        }
        await resolveAhead(resource, readsWebKitFileHeaders: true)
        if let link = session.fileLookup.resolvedLink(for: resource.id) { return link.byteCount }

        guard !Task.isCancelled, !session.hasFileSession, Self.canAttempt(resource),
              let element = Self.elementURL(for: resource, on: session.site) else { return nil }
        let signedRevision = session.fileSessionRevision
        guard let url = try? await signedFileURL(for: element), !Task.isCancelled,
              let target = await fileHeaders(at: url), !Task.isCancelled,
              session.fileSessionRevision == signedRevision else { return nil }
        session.noteFileSession(ifCurrent: signedRevision)
        session.fileLookup.storeLink(target, for: resource.id)
        return target.byteCount
    }

    private func signedFileURL(for element: URL) async throws -> URL? {
        async let signedLink = client.ssoURL(for: element)
        let view = await takeResolver()
        let link = try await signedLink
        Perf.mark("file sign-in link ready")
        usingExistingSession = false
        return try await resolveFileURL(viewer: link, in: view, timeout: .seconds(20))
    }

    private func fileHeaders(at url: URL, cookies: [HTTPCookie]? = nil) async -> Lookup.Link? {
        let scoped: [HTTPCookie]
        if let cookies {
            scoped = cookies
        } else {
            scoped = CookieScope.filter(await session.allCookies(), forHosts: [url.host() ?? ""])
        }
        return await Self.followToFile(url, cookies: scoped, origin: session.site.baseURL)
    }

    /// Inside the existing website session: a freshly signed viewer frame read from the element page,
    /// then the element page itself, each loaded in the resolver web view. Returns the first result `use` gives.
    private func resolveInWebKit<T>(
        _ element: URL, elementId: Int, revision: Int, use: (URL) async throws -> T?
    ) async throws -> T? {
        usingExistingSession = true
        if let launch = try await viewerLaunch(for: element, elementId: elementId), session.fileSessionRevision == revision,
           let url = try await resolveFileURL(viewer: launch, in: await takeResolver(), timeout: .seconds(2)),
           let result = try await use(url) {
            return result
        }
        guard session.fileSessionRevision == revision,
              let url = try await resolveFileURL(viewer: element, in: await takeResolver(), timeout: .seconds(3))
        else { return nil }
        return try await use(url)
    }

    private func resolveNatively(_ element: URL, elementId: Int) async -> NativeFileLink.Found? {
        guard !Task.isCancelled else { return nil }
        let cookies = await session.allCookies()
        let found = await NativeFileLink.resolve(
            element: element, elementId: elementId, siteCookies: cookies, using: session.fileLookup.nativeClient(origin: session.site.baseURL))
        if found != nil { Perf.mark("file link resolved natively") }
        return found
    }

    /// Where the download link leads, read from the response headers only; the body is not fetched.
    /// Cookies go along only while the target stays on the link's own host.
    private static func followToFile(_ link: URL, cookies: [HTTPCookie], origin: URL) async -> Lookup.Link? {
        guard let http = await HostedFetch.finalAddress(of: link, cookies: cookies), (200..<300).contains(http.statusCode),
              http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/html") == false,
              let target = http.url, ItslearningHosts.isHostedFile(target, site: origin) else { return nil }
        let sameHost = ItslearningHosts.sameOrigin(target, link)
        let length = http.expectedContentLength
        return .init(url: target, cookies: sameHost ? cookies : [], byteCount: length >= 0 ? length : nil)
    }

    private static func elementURL(for resource: Resource, on site: Site) -> URL? {
        var components = URLComponents(url: site.baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/LearningToolElement/ViewLearningToolElement.aspx"
        components?.queryItems = [URLQueryItem(name: "LearningToolElementId", value: String(resource.elementId))]
        return components?.url
    }

    // The element's HTML often includes the signed viewer frame. Reading that link
    // can skip rendering the surrounding course page. Swift picks the frame out of the page.
    private func viewerLaunch(for element: URL, elementId: Int) async throws -> URL? {
        try Task.checkCancellation()
        // Off the site's origin the read throws, and the lookup goes on without the frame.
        let response = try? await session.read(element.absoluteString, .viewerLaunch)
        try Task.checkCancellation()
        guard let page = response.map({ String(decoding: $0.body, as: UTF8.self) }), !page.isEmpty,
              let url = FileViewerPage.viewerFrame(in: page, base: element, elementId: elementId),
              ItslearningHosts.isHostedFile(url, site: session.site.baseURL) else { return nil }
        Perf.mark("file signed viewer frame found")
        return url
    }

    /// `cookies` come with a link plain HTTP found; without them the link came through WebKit.
    private func fetchCourseFile(_ url: URL, cookies: [HTTPCookie]? = nil) async throws -> Staged? {
        Perf.mark("file download link ready")
        if let cookies {
            return try await HostedFetch.downloadWithCookieHeader(url, cookies: cookies, onPDFPage: onPDFPage)
        }
        // WebKit found this one, so the next lookup will likely want a warm resolver too.
        Self.prepareResolver(for: session)
        let cookies = CookieScope.filter(await session.allCookies(), forHosts: [url.host() ?? ""])
        if let staged = try await HostedFetch.downloadWithCookieHeader(url, cookies: cookies, onPDFPage: onPDFPage) {
            return staged
        }
        return try await HostedFetch.courseFileWithSessionCookies(url, sessionCookies: await session.allCookies())
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let resolverView, message.webView === resolverView,
              Self.isTrustedFrame(message.frameInfo, site: session.site.baseURL),
              let text = message.body as? String, let url = URL(string: text) else { return }
        finish(with: url)
    }

    /// The resolver script runs in every frame, so only the page itself and itslearning's own frames
    /// may answer. A third-party frame (an LTI tool, an embed) can never name the file to fetch.
    ///
    /// `nil` is a load Laer started itself, as WebKit reports those before Safari 18.4 (`safari-7620-branch`).
    static func isTrustedFrame(_ frame: WKFrameInfo?, site: URL) -> Bool {
        guard let frame else { return true }
        if frame.isMainFrame { return true }
        let origin = frame.securityOrigin
        return ItslearningHosts.isSessionOrigin(scheme: origin.protocol, host: origin.host, port: origin.port, site: site)
    }

    /// WebKit declares that there always is one. Read by name, or the compiler may leave out the check for `nil`.
    private static func sourceFrame(of action: WKNavigationAction) -> WKFrameInfo? {
        action.value(forKey: #keyPath(WKNavigationAction.sourceFrame)) as? WKFrameInfo
    }

    /// The PDF viewer's address names the file, so the viewer itself never needs to load.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === resolverView, let url = action.request.url else { return .allow }
        // The script answers for whatever page is loaded, so a third-party frame may not choose that page, and the page
        // never leaves itslearning: a site it is sent on to could otherwise name the file.
        if action.targetFrame?.isMainFrame == true,
           !Self.isTrustedFrame(Self.sourceFrame(of: action), site: session.site.baseURL)
            || !(url.scheme == "about" || ItslearningHosts.isHostedFile(url, site: session.site.baseURL)) {
            return .cancel
        }
        if usingExistingSession, action.targetFrame?.isMainFrame == true,
           ItslearningHosts.sameOrigin(url, session.site.baseURL),
           FileViewerPage.isSignInPage(url) {
            sawSignInPage = true
            finish(with: nil)
            return .cancel
        }
        guard let file = Self.fileNamed(by: action, site: session.site.baseURL) else { return .allow }
        finish(with: file)
        return .cancel
    }

    /// As for the script's answers: a third-party frame can name no file, by moving itself to an address that does.
    private static func fileNamed(by action: WKNavigationAction, site: URL) -> URL? {
        guard let url = action.request.url,
              isTrustedFrame(sourceFrame(of: action), site: site),
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "FileDownloadUrl" })?.value,
              let file = URL(string: value, relativeTo: url)?.absoluteURL,
              ItslearningHosts.isHostedFile(file, site: site) else { return nil }
        return file
    }

    private func finish(with url: URL?) {
        guard let waiting else { return }
        if let url, !ItslearningHosts.isHostedFile(url, site: session.site.baseURL) { return }
        self.waiting = nil
        resolverView = nil
        waiting.resume(returning: url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === resolverView else { return }
        // A new request can cancel the standby view's empty page.
        if (error as? URLError)?.code == .cancelled, navigation !== resolverNavigation { return }
        finish(with: nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === resolverView { finish(with: nil) }
    }

    /// Images, styles and fonts aren't needed to find a file, and skipping them saves most of the load.
    private static func loadBlockList() async -> WKContentRuleList? {
        if let blockList { return blockList }
        let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image","style-sheet","font","media"]},"action":{"type":"block"}}]"#
        guard let store = WKContentRuleListStore.default() else { return nil }
        // Change the identifier if the rules change so WebKit discards the old list.
        let identifier = "LaerFileResolver.v1"
        let list: WKContentRuleList?
        if let cached = try? await store.contentRuleList(forIdentifier: identifier) {
            list = cached
        } else {
            list = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules)
        }
        blockList = list
        return list
    }

    /// Start the next resolver's web process without making any website request.
    static func prepareResolver(for session: WebSession) {
        guard session.fileLookup.standbyResolver == nil else { return }
        let store = session.dataStore
        session.fileLookup.standbyResolver = Task(priority: .utility) {
            let view = await makeResolverView(in: store)
            if !Task.isCancelled { view.loadHTMLString("", baseURL: nil) }
            return view
        }
    }

    private func takeResolver() async -> WKWebView {
        if let standby = session.fileLookup.standbyResolver {
            session.fileLookup.standbyResolver = nil
            return await standby.value
        }
        return await Self.makeResolverView(in: session.dataStore)
    }

    static func makeResolverView(in dataStore: WKWebsiteDataStore) async -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        if let list = await Self.loadBlockList() {
            configuration.userContentController.add(list)
        }
        configuration.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: configuration)
    }

    /// Loads the viewer off screen in an isolated script world and waits for a file URL.
    func resolveFileURL(viewer: URL, in view: WKWebView, timeout: Duration) async throws -> URL? {
        try Task.checkCancellation()
        let controller = view.configuration.userContentController
        controller.add(self, contentWorld: Self.world, name: "file")
        view.navigationDelegate = self
        resolverView = view
        let expiry = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { self?.finish(with: nil) }
        }
        defer {
            expiry.cancel()
            view.navigationDelegate = nil
            resolverNavigation = nil
            view.stopLoading()
            controller.removeScriptMessageHandler(forName: "file", contentWorld: Self.world)
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting = continuation
                Perf.mark("file resolver navigation started")
                resolverNavigation = view.load(URLRequest(url: viewer))
                if resolverNavigation == nil { finish(with: nil) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(with: nil) }
        }
        try Task.checkCancellation()
        return result
    }
}
