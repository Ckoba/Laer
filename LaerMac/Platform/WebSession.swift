import AppKit
import AuthenticationServices
import Foundation
import Observation
import LaerCore
import WebKit

@MainActor
final class OAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let window = NSApp.keyWindow
            ?? NSApp.mainWindow
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
            ?? NSApp.windows.first(where: \.isVisible)
        {
            return window
        }
        NSApp.activate(ignoringOtherApps: true)
        return NSApp.windows.first ?? ASPresentationAnchor()
    }
}

/// Owns the website session and the one web view used for sign-in and same-origin reads.
@MainActor
@Observable
final class WebSession: NSObject {
    let site: Site
    /// Created on first use for sign-in, same-origin reads, or preparing the file session.
    @ObservationIgnored lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        #if DEBUG
        view.isInspectable = true
        #endif
        return view
    }()
    let dataStore = WKWebsiteDataStore.nonPersistent()
    private(set) var currentHost: String?
    private var navigationWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored let fileLookup = FileAcquirer.Lookup()
    private(set) var hasFileSession = false
    private(set) var fileSessionRevision = 0

    /// Called after each finished navigation, so sign-in can notice the return to the site.
    var onNavigationFinished: (() -> Void)?
    var onLoadFailed: (() -> Void)?

    init(site: Site) {
        self.site = site
        super.init()
    }

    var isOnSiteOrigin: Bool {
        webView.url.map { ItslearningHosts.sameOrigin($0, site.baseURL) } ?? false
    }

    func loadSite() {
        webView.load(URLRequest(url: site.baseURL))
    }

    /// Loads the site and waits for navigation to settle, including sign-on redirects.
    func loadSiteAndWait(timeout: Duration = .seconds(20)) async {
        loadSite()
        await waitForNavigation(timeout: timeout)
    }

    func waitForNavigation(timeout: Duration) async {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { self?.releaseWaiters() }
        }
        await withCheckedContinuation { navigationWaiters.append($0) }
        timer.cancel()
    }

    private func releaseWaiters() {
        let waiters = navigationWaiters
        navigationWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// A small same-origin page, so reads don't keep a full dashboard running.
    func loadLightPage() async {
        webView.load(URLRequest(url: site.baseURL.appending(path: "robots.txt")))
        await waitForNavigation(timeout: .seconds(15))
    }

    var cookieStore: WKHTTPCookieStore { dataStore.httpCookieStore }

    /// How one in-page GET is made. Each read keeps its own headers, redirect, timeout and size rules.
    struct PageFetch {
        var accept: String
        /// The Fetch API's request mode; nil keeps the browser's default.
        var mode: String?
        var redirect: String
        var timeoutMilliseconds: Int?
        /// The body is kept only for a 2xx `text/html` answer, at most `maxBytes` when one is given.
        var htmlOnly: Bool
        var maxBytes: Int?

        static let json = PageFetch(accept: "application/json", mode: "same-origin", redirect: "follow", timeoutMilliseconds: nil,
                                    htmlOnly: false, maxBytes: nil)
        /// One of the site's own pages, as a string, without loading it or its frames.
        static let page = PageFetch(accept: "text/html", mode: "same-origin", redirect: "follow", timeoutMilliseconds: 8000,
                                    htmlOnly: true, maxBytes: 4_194_304)
        /// An element's page, for the signed viewer frame it often names. Redirects are not followed, and a
        /// slow page is left for the resolver.
        static let viewerLaunch = PageFetch(accept: "text/html", mode: nil, redirect: "manual", timeoutMilliseconds: 1500,
                                            htmlOnly: true, maxBytes: nil)
    }

    /// The one in-page fetch. The address and options are passed as arguments, never interpolated into script.
    private static let pageFetchScript = """
    const readBody = async (response) => {
        if (maxBytes <= 0 || !response.body) { return response.text(); }
        const reader = response.body.getReader();
        const decoder = new TextDecoder();
        let bytes = 0;
        let text = '';
        while (true) {
            const {value, done} = await reader.read();
            if (done) { return text + decoder.decode(); }
            bytes += value.byteLength;
            if (bytes > maxBytes) {
                await reader.cancel();
                return '';
            }
            text += decoder.decode(value, {stream: true});
        }
    };
    const init = {credentials: 'same-origin', redirect: redirect, headers: {'Accept': accept}};
    if (mode) { init.mode = mode; }
    if (timeout > 0) { init.signal = AbortSignal.timeout(timeout); }
    const response = await fetch(path, init);
    const contentType = response.headers.get('Content-Type') || '';
    let body = '';
    if (!htmlOnly) {
        body = await response.text();
    } else {
        const length = Number(response.headers.get('Content-Length'));
        if (response.ok && contentType.toLowerCase().startsWith('text/html') && (maxBytes <= 0 || length <= maxBytes)) {
            body = await readBody(response);
        }
    }
    return {
        status: response.status,
        contentType,
        retryAfter: response.headers.get('Retry-After') || '',
        finalURL: response.url,
        body
    };
    """

    /// Runs one fixed same-origin GET. A REST route reads as JSON, a site page as HTML.
    func read(_ request: ReadRequest) async throws -> ReadResponse {
        let fetch: PageFetch = switch request.accept {
        case .json: .json
        case .page: .page
        }
        return try await read(request.relativeURLString, fetch)
    }

    /// Runs one GET from the site's own page, so it carries only the website session's same-origin cookies.
    func read(_ path: String, _ fetch: PageFetch) async throws -> ReadResponse {
        guard isOnSiteOrigin else { throw APIError.signedOut }
        let result = try await webView.callAsyncJavaScript(
            Self.pageFetchScript,
            arguments: [
                "path": path, "accept": fetch.accept, "mode": fetch.mode ?? "", "redirect": fetch.redirect,
                "timeout": fetch.timeoutMilliseconds ?? 0, "htmlOnly": fetch.htmlOnly, "maxBytes": fetch.maxBytes ?? 0,
            ],
            contentWorld: .defaultClient
        )
        guard let fields = result as? [String: Any], let status = fields["status"] as? Int else {
            throw APIError.notJSON
        }
        return ReadResponse(
            status: status,
            contentType: fields["contentType"] as? String ?? "",
            retryAfter: (fields["retryAfter"] as? String).flatMap(TimeInterval.init),
            finalURL: (fields["finalURL"] as? String).flatMap(URL.init(string:)),
            body: Data((fields["body"] as? String ?? "").utf8)
        )
    }

    func allCookies() async -> [HTTPCookie] {
        await dataStore.httpCookieStore.allCookies()
    }

    /// Establish the same account's website session on a small page, without visiting any files.
    func prepareFileSession(client: ItslearningClient) async {
        guard !hasFileSession else { return }
        let revision = fileSessionRevision
        let page = site.baseURL.appending(path: "robots.txt")
        guard let link = try? await client.ssoURL(for: page), !Task.isCancelled,
              ItslearningHosts.sameOrigin(link, site.baseURL), revision == fileSessionRevision, !hasFileSession else { return }
        webView.load(URLRequest(url: link))
        await waitForNavigation(timeout: .seconds(15))
        if !Task.isCancelled, webView.url == page, revision == fileSessionRevision {
            hasFileSession = true
            Perf.mark("file site session ready")
        }
    }

    /// A signed-in download leaves a reusable website session.
    func noteFileSession(ifCurrent revision: Int) {
        guard revision == fileSessionRevision else { return }
        hasFileSession = true
    }

    func invalidateFileSession(ifCurrent revision: Int? = nil) {
        guard revision == nil || revision == fileSessionRevision else { return }
        hasFileSession = false
        fileSessionRevision += 1
        fileLookup.invalidate()
    }

    /// Removes this app's website data, which ends its session. Saved files are not touched.
    func clearWebsiteData() async {
        invalidateFileSession()
        webView.stopLoading()
        releaseWaiters()
        currentHost = nil
        await Self.clear(dataStore)
    }

    static func clearLegacyWebsiteData() async {
        await clear(.default())
    }

    private static func clear(_ store: WKWebsiteDataStore) async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records)
    }
}

extension WebSession: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        Self.permitsNavigation(to: navigationAction.request.url) ? .allow : .cancel
    }

    private static func permitsNavigation(to url: URL?) -> Bool {
        switch url?.scheme?.lowercased() {
        case "https": url?.host() != nil
        case "about": true
        default: false
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        currentHost = webView.url?.scheme == "https" ? webView.url?.host() : nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        releaseWaiters()
        onNavigationFinished?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        releaseWaiters()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        releaseWaiters()
        let code = (error as? URLError)?.code
        if code == .notConnectedToInternet || code == .networkConnectionLost || code == .timedOut || code == .cannotFindHost {
            onLoadFailed?()
        }
    }
}

extension WebSession: WKUIDelegate {
    /// Sign-in pages may open pop-ups. Keep them in this view so the session stays together.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, Self.permitsNavigation(to: navigationAction.request.url) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

/// Same-origin reads inside the app's WebKit session.
struct WebKitTransport: ReadTransport {
    let session: WebSession

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        try await session.read(request)
    }
}
