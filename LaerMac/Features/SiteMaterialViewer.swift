import CryptoKit
import LaerCore
import SwiftUI
import WebKit

/// A material that needs the site's own interface. It uses Laer's in-memory website session.
struct SiteMaterialViewer: View {
    @Environment(AppModel.self) private var model
    let target: URL
    let resourceID: String
    @State private var page: Page?
    @State private var problem: Problem?
    @State private var loading = true
    @State private var providers: [URL] = []

    private struct Page {
        let source: URL
        let session: WebSession
        let policy: SiteMaterialPolicy
        let rules: WKContentRuleList
    }

    private enum Problem {
        case failed, signInRequired
    }

    var body: some View {
        Group {
            if problem == .signInRequired {
                VStack(alignment: .leading, spacing: Space.s8) {
                    EmptyLine("Sign in again to view this item.")
                    TextButton("Sign in", role: .primary) { model.retrySignInPage() }
                }
            } else if problem == .failed {
                VStack(alignment: .leading, spacing: Space.s8) {
                    EmptyLine("Laer couldn’t load this item’s website view.")
                    TextButton("Open on the website", role: .primary) { NSWorkspace.shared.open(target) }
                }
            } else if let page, page.session === model.webSession {
                VStack(alignment: .leading, spacing: Space.s8) {
                    ForEach(providers, id: \.self) { url in
                        CourseMediaView(media: .provider(url), website: target)
                    }
                    MaterialWebView(source: page.source, session: page.session, policy: page.policy, rules: page.rules) { event in
                        guard page.session === model.webSession else { return }
                        switch event {
                        case .loading:
                            loading = true
                            providers = []
                        case .loaded:
                            loading = false
                        case .provider(let url):
                            if !providers.contains(url) { providers.append(url) }
                        case .signInRequired:
                            problem = .signInRequired
                        case .failed:
                            if problem == nil { problem = .failed }
                        }
                    }
                    .frame(height: 560)
                    .overlay { if loading { Spinner() } }
                }
            } else {
                Spinner()
            }
        }
        .task(id: target) { await prepare() }
    }

    private func prepare() async {
        page = nil
        problem = nil
        loading = true
        providers = []
        guard let session = model.webSession,
              let policy = SiteMaterialPolicy(site: session.site.baseURL),
              policy.permitsNavigation(to: target) else {
            problem = .failed
            return
        }
        let account = CollectionSession(model)
        do {
            // A viewer with no rules must never make a request using the signed-in store.
            let rules = try await policy.compileRules()
            guard account.isCurrent(model), session === model.webSession else { return }
            let entry = if model.usesWebsiteSignIn {
                target
            } else {
                try await model.fetch(key: "material-viewer:\(resourceID)") { try await $0.ssoURL(for: target) }
            }
            guard account.isCurrent(model), session === model.webSession else { return }
            guard policy.permitsNavigation(to: entry, signedEntry: entry) else {
                problem = policy.isSignInURL(entry) ? .signInRequired : .failed
                return
            }
            page = Page(source: entry, session: session, policy: policy, rules: rules)
        } catch APIError.signedOut {
            if account.isCurrent(model) { problem = .signInRequired }
        } catch {
            if account.isCurrent(model) { problem = .failed }
        }
    }
}

struct SiteMaterialPolicy {
    private static let resourceHost = ItslearningHosts.resource
    /// itslearning serves every site's stylesheets, fonts and interface images from this host.
    private static let assetHost = "cdn.itslearning.com"
    /// itslearning's extension platform signs an activity's LTI tool launch here, inside the page's frame.
    private static let platformHost = "platform.itslearning.com"
    private static let platformLaunchPaths: Set<String> = ["/loginsso.aspx", "/lti/ltilink.aspx"]
    /// itslearning hosts each customer's Kaltura application framework (KAF), the video tool, on its own subdomain.
    private static let mediaToolSuffix = ".kaf.itslearning.com"
    private static let mediaToolFrames = [
        "^https://[a-z0-9-]+\\.kaf\\.itslearning\\.com/", "^https://[a-z0-9-]+\\.kaf\\.itslearning\\.com:443/",
    ]
    private static let signInHosts = ["login.itslearning.com", "login.microsoftonline.com", "accounts.google.com"]
    private let site: URL
    private let host: String

    init?(site: URL) {
        guard site.scheme == "https", (site.port ?? 443) == 443,
              site.user() == nil, site.password() == nil, let host = site.host(percentEncoded: true) else { return nil }
        self.site = site
        self.host = host.lowercased()
    }

    func isInstitutionURL(_ url: URL) -> Bool {
        url.user() == nil && url.password() == nil && ItslearningHosts.sameOrigin(url, site)
    }

    func permitsNavigation(to url: URL, signedEntry: URL? = nil, mainFrame: Bool = true) -> Bool {
        if !mainFrame, Self.isMediaToolLaunch(url) || Self.isEmptyFrame(url) { return true }
        guard isInstitutionURL(url), !isSignInURL(url) else { return false }
        // The SSO exchange can give the viewer an entry ticket on the institution's own origin.
        if url == signedEntry, url.path.lowercased() == "/loginsso.aspx" { return true }
        return ActivityRoutes.permitsViewerNavigation(url, site: site, mainFrame: true)
    }

    /// The steps of an activity's video tool: the platform's signed launch, then the customer's KAF host.
    /// Only a frame inside the institution's page may load them; the viewer itself never leaves the institution.
    static func isMediaToolLaunch(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", (url.port ?? 443) == 443, url.user() == nil, url.password() == nil,
              let host = url.host(percentEncoded: true)?.lowercased() else { return false }
        if host == platformHost { return platformLaunchPaths.contains(url.path.lowercased()) }
        guard host.hasSuffix(mediaToolSuffix) else { return false }
        let tenant = host.dropLast(mediaToolSuffix.count)
        return !tenant.isEmpty && tenant.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// A frame a script fills itself, as the video tool's player does. It makes no request.
    static func isEmptyFrame(_ url: URL) -> Bool {
        ["about:blank", "about:srcdoc"].contains(url.absoluteString.lowercased())
    }

    func isSignInURL(_ url: URL) -> Bool {
        if let host = url.host()?.lowercased(), Self.signInHosts.contains(host) || host == "login." + self.host {
            return true
        }
        guard isInstitutionURL(url) else { return false }
        let path = url.path.lowercased()
        return path == "/login" || path.hasPrefix("/login/") || path.hasSuffix("/login.aspx")
            || path == "/oauth2/authorize.aspx"
    }

    var ruleSource: String {
        func allow(_ filter: String, types: [String]? = nil, inFrames frames: [String]? = nil) -> [String: Any] {
            var trigger: [String: Any] = ["url-filter": filter]
            trigger["resource-type"] = types
            trigger["if-frame-url"] = frames
            return ["trigger": trigger, "action": ["type": "ignore-previous-rules"]]
        }

        func allowOrigin(_ host: String, types: [String]? = nil) -> [[String: Any]] {
            let escaped = NSRegularExpression.escapedPattern(for: host)
            return [allow("^https://\(escaped)/", types: types), allow("^https://\(escaped):443/", types: types)]
        }

        // The attachment host serves uploaded content. Allow only images and media there.
        // The asset host serves the site's own styling. Scripts and raw requests (fetch/XHR) require the
        // institution's HTTPS origin, except inside the video tool's frame.
        var rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
        ]
        rules += allowOrigin(host)
        rules += allowOrigin(Self.resourceHost, types: ["image", "media"])
        rules += allowOrigin(Self.assetHost, types: ["style-sheet", "font", "image"])
        // The video tool's launch frames. Navigation policy limits them to the launch paths and to subframes.
        rules += allowOrigin(Self.platformHost, types: ["document"])
        rules += Self.mediaToolFrames.map { allow($0, types: ["document"]) }
        // The tool's player and media come from the customer's Kaltura deployment, whose hosts vary by region
        // and only the tool knows, and the player streams through blob: URLs. Allow these loads over HTTPS on
        // the default port, without credentials in the URL, from the tool's own frame only, never from the
        // institution's page or the platform's launch frame.
        rules += ["^https://[^/:@]+/", "^https://[^/:@]+:443/"].map { allow($0, inFrames: Self.mediaToolFrames) }
        rules.append(allow("^blob:", inFrames: Self.mediaToolFrames))
        rules.append(allow("^data:", types: ["image", "font", "media"]))
        rules.append(allow("^blob:", types: ["image", "font", "media"]))
        // Every trigger and action consists solely of JSON strings and arrays.
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor
    func compileRules() async throws -> WKContentRuleList {
        guard let store = WKContentRuleListStore.default() else { throw CocoaError(.featureUnsupported) }
        let source = ruleSource
        let digest = SHA256.hash(data: Data(source.utf8))
        let identifier = "LaerSiteMaterial-\(digest.map { String(format: "%02x", $0) }.joined())"
        if let cached = try? await store.contentRuleList(forIdentifier: identifier) { return cached }
        guard let rules = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: source)
        else { throw CocoaError(.featureUnsupported) }
        return rules
    }

    /// Page preferences for the site view. A video player may take the screen when the user asks; Esc returns.
    @MainActor
    static func configure(_ preferences: WKPreferences) {
        preferences.javaScriptCanOpenWindowsAutomatically = false
        preferences.isElementFullscreenEnabled = true
    }

    static let passwordCheck = #"""
    document.evaluate("\#(ActivityContent.passwordInputXPath)", document, null,
        XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue !== null
    """#

    static let inspectionScript = """
    (() => {
        const report = window.webkit.messageHandlers.material;
        const seen = new Set();
        const observer = new MutationObserver(inspect);
        function inspect() {
            if (\(passwordCheck)) {
                report.postMessage({ signIn: true });
                observer.disconnect();
                return;
            }
            for (const frame of document.querySelectorAll('iframe[src]')) {
                if (!frame.src || seen.has(frame.src)) continue;
                seen.add(frame.src);
                report.postMessage({ frame: frame.src });
            }
        }
        observer.observe(document, {
            childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'type']
        });
        inspect();
    })();
    """
}

private struct MaterialWebView: NSViewRepresentable {
    enum Event {
        case loading, loaded, provider(URL), signInRequired, failed
    }

    let source: URL
    let session: WebSession
    let policy: SiteMaterialPolicy
    let rules: WKContentRuleList
    let onEvent: (Event) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(policy: policy, onEvent: onEvent) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = session.dataStore
        SiteMaterialPolicy.configure(configuration.preferences)
        let controller = configuration.userContentController
        controller.add(rules)
        controller.add(context.coordinator, contentWorld: .defaultClient, name: "material")
        controller.addUserScript(WKUserScript(source: SiteMaterialPolicy.inspectionScript,
                                              injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isHidden = true
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.source != source else { return }
        coordinator.source = source
        view.load(URLRequest(url: source))
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "material", contentWorld: .defaultClient)
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let policy: SiteMaterialPolicy
        let onEvent: (Event) -> Void
        var source: URL?
        private var navigation: WKNavigation?
        private var requiresSignIn = false

        init(policy: SiteMaterialPolicy, onEvent: @escaping (Event) -> Void) {
            self.policy = policy
            self.onEvent = onEvent
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame, let url = action.request.url else { return .cancel }
            if policy.isSignInURL(url) {
                requireSignIn(in: webView)
                return .cancel
            }
            if policy.permitsNavigation(to: url, signedEntry: frame.isMainFrame ? source : nil,
                                        mainFrame: frame.isMainFrame) { return .allow }
            if action.navigationType == .other, frame.isMainFrame { onEvent(.failed) }
            return .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard let http = response.response as? HTTPURLResponse, let url = http.url else {
                if response.isForMainFrame { onEvent(.failed) }
                return .cancel
            }
            if policy.isSignInURL(url) || (policy.isInstitutionURL(url) && http.statusCode == 401) {
                requireSignIn(in: webView)
                return .cancel
            }
            guard policy.permitsNavigation(to: url, signedEntry: response.isForMainFrame ? source : nil,
                                           mainFrame: response.isForMainFrame),
                  (200..<300).contains(http.statusCode), response.canShowMIMEType else {
                if response.isForMainFrame { onEvent(.failed) }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            self.navigation = navigation
            webView.isHidden = true
            onEvent(.loading)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task {
                let result = try? await webView.callAsyncJavaScript(
                    "return \(SiteMaterialPolicy.passwordCheck)", contentWorld: .defaultClient
                )
                guard webView.navigationDelegate === self, navigation === self.navigation, !requiresSignIn else { return }
                switch result as? Bool {
                case true?: requireSignIn(in: webView)
                case false?:
                    webView.isHidden = false
                    onEvent(.loaded)
                case nil: onEvent(.failed)
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let webView = message.webView, webView.navigationDelegate === self,
                  let url = message.frameInfo.request.url, policy.isInstitutionURL(url),
                  let fields = message.body as? [String: Any] else { return }
            if fields["signIn"] as? Bool == true {
                requireSignIn(in: webView)
            } else if let frame = fields["frame"] as? String, let url = URL(string: frame), CourseMedia.providerAllows(url) {
                onEvent(.provider(url))
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            navigationFailed(in: webView, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            navigationFailed(in: webView, error: error)
        }

        private func navigationFailed(in webView: WKWebView, error: Error) {
            let details = (error as NSError).userInfo
            let url = (details[NSURLErrorFailingURLErrorKey] as? URL)
                ?? (details[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
            if let url, policy.isSignInURL(url) {
                requireSignIn(in: webView)
            } else if (error as? URLError)?.code != .cancelled {
                onEvent(.failed)
            }
        }

        private func requireSignIn(in webView: WKWebView) {
            requiresSignIn = true
            webView.isHidden = true
            onEvent(.signInRequired)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onEvent(.failed) }
    }
}
