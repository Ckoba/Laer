import Foundation
import LaerCore
import Testing
import WebKit
@testable import Laer

@MainActor
struct SiteMaterialSecurityTests {
    private let site = URL(string: "https://example.itslearning.com")!

    @Test func websiteJSONReadsRequireSameOriginThroughRedirects() async throws {
        let session = try await websiteSession()
        _ = try await session.webView.callAsyncJavaScript(
            """
            globalThis.fetch = async (path, options) => {
                // Model a benign redirect response without sending a network request.
                const request = new Request(path, options);
                if (path === '/redirected' && request.mode === 'same-origin') {
                    throw new TypeError('Fixture redirect crossed origins');
                }
                return new Response('{"fixture":true}', {headers: {'Content-Type': 'application/json'}});
            };
            """,
            contentWorld: .defaultClient
        )
        let sameOrigin = try await session.read(ReadRequest(path: "/same-origin", routeTemplate: "fixture"))
        #expect(sameOrigin.status == 200)
        await #expect(throws: (any Error).self) {
            try await session.read(ReadRequest(path: "/redirected", routeTemplate: "fixture"))
        }
    }

    @Test func activityPageSizeLimitCountsUTF8Bytes() async throws {
        let session = try await websiteSession()
        _ = try await session.webView.callAsyncJavaScript(
            """
            globalThis.fetch = async (path) => {
                const trailer = path === '/too-large' ? 'x' : '';
                const html = '<p>' + 'é'.repeat(2_097_148) + '</p>' + ' ' + trailer;
                const bytes = new TextEncoder().encode(html);
                const stream = new ReadableStream({
                    start(controller) {
                        // Split the first multibyte character between the two chunks.
                        controller.enqueue(bytes.subarray(0, 4));
                        controller.enqueue(bytes.subarray(4));
                        controller.close();
                    }
                });
                return new Response(stream, {headers: {'Content-Type': 'text/html'}});
            };
            """,
            contentWorld: .defaultClient
        )
        let withinLimit = try await session.read("/at-limit", .page)
        #expect(withinLimit.body.count == 4_194_304)
        #expect(withinLimit.body.starts(with: "<p>é".utf8))
        let overLimit = try await session.read("/too-large", .page)
        #expect(overLimit.body.count == 0)
    }

    private func websiteSession() async throws -> WebSession {
        let institution = Site(shortName: "example", title: "Example", baseURL: site, customerId: 1)
        let session = WebSession(site: institution)
        try await HTMLLoader().load("<p>Fixture</p>", at: site, in: session.webView)
        try #require(session.isOnSiteOrigin)
        return session
    }

    @Test func readerProbeLogsOnlyKnownRouteTemplates() {
        let institution = Site(shortName: "example", title: "Example", baseURL: site, customerId: 1)
        let sanitizer = ReaderPerfProbe.Sanitizer(site: institution)
        let download = URL(string: "https://example.itslearning.com/PrivateCourse/Alice.html?ticket=fixture")!
        let proxy = URL(string: "https://example.itslearning.com/Proxy/DownloadRedirect.ashx?FileId=7")!
        let external = URL(string: "https://example.invalid/download/file.pdf")!

        #expect(sanitizer.urlTemplate(download) == "site /{path}")
        #expect(sanitizer.urlTemplate(proxy) == "site /Proxy/DownloadRedirect.ashx")
        #expect(sanitizer.urlTemplate(external) == "ext-other /{path}")
    }

    @Test func materialRulesAllowOnlyTheExactInstitutionAndPassiveAttachmentAssets() async throws {
        let policy = try #require(SiteMaterialPolicy(site: site))
        let rules = try JSONDecoder().decode([Rule].self, from: Data(policy.ruleSource.utf8))
        _ = try await policy.compileRules()

        #expect(allowed("https://example.itslearning.com/material.js", as: "script", by: rules))
        #expect(allowed("https://example.itslearning.com:443/material", as: "document", by: rules))
        #expect(allowed("https://example.itslearning.com/endpoint", as: "raw", by: rules))
        #expect(allowed("https://resource.itslearning.com/material.png", as: "image", by: rules))
        #expect(allowed("https://resource.itslearning.com/material.mp4", as: "media", by: rules))
        #expect(allowed("data:image/png;base64,AA", as: "image", by: rules))

        for address in [
            "http://example.itslearning.com/material",
            "https://example.itslearning.com:8443/material",
            "https://example.itslearning.com.invalid/material",
            "https://example.itslearning.com@other.invalid/material",
            "https://other.itslearning.com/material",
            "https://resource.itslearning.com/material",
            "https://player.vimeo.com/video/synthetic",
        ] {
            for type in ["script", "raw", "document"] {
                #expect(!allowed(address, as: type, by: rules))
            }
        }
    }

    /// A custom activity's page takes its styling from itslearning's asset host, and its video is an LTI tool
    /// launched through itslearning's extension platform into a Kaltura (KAF) frame that loads its player and
    /// media from the institution's Kaltura deployment.
    @Test func materialRulesLoadItslearningStylingAndScopeTheVideoToolFrame() async throws {
        let policy = try #require(SiteMaterialPolicy(site: site))
        let rules = try JSONDecoder().decode([Rule].self, from: Data(policy.ruleSource.utf8))
        _ = try await policy.compileRules()
        let page = "https://example.itslearning.com/CustomActivity/CustomActivityOverview.aspx?CustomActivityId=1"
        let tool = "https://example.kaf.itslearning.com/browseandembed/index/media-redirect/entryid/0_synthetic"

        for type in ["style-sheet", "font", "image"] {
            #expect(allowed("https://cdn.itslearning.com/v1.0/skins/itsl.css", as: type, by: rules, in: page))
        }
        for type in ["raw", "document", "media"] {
            #expect(!allowed("https://cdn.itslearning.com/v1.0/skins/itsl.css", as: type, by: rules, in: page))
        }
        #expect(allowed("https://platform.itslearning.com/LoginSSO.aspx?Signature=synthetic", as: "document", by: rules, in: page))
        #expect(allowed(tool, as: "document", by: rules, in: page))
        for type in ["script", "raw", "image"] {
            #expect(!allowed("https://platform.itslearning.com/endpoint", as: type, by: rules, in: page))
        }

        // The tool's player and media come from a deployment host Laer cannot know ahead of time.
        let player = "https://kaltura.example.invalid/p/1/playManifest/a.m3u8"
        for type in ["script", "raw", "media", "style-sheet"] {
            #expect(allowed(player, as: type, by: rules, in: tool))
            #expect(!allowed(player, as: type, by: rules, in: page))
        }
        #expect(allowed("blob:https://example.kaf.itslearning.com/synthetic", as: "script", by: rules, in: tool))
        #expect(!allowed("blob:https://example.itslearning.com/synthetic", as: "script", by: rules, in: page))
        #expect(!allowed(player, as: "script", by: rules, in: "https://platform.itslearning.com/Lti/LtiLink.aspx"))
        #expect(!allowed("http://kaltura.example.invalid/player.js", as: "script", by: rules, in: tool))
        // Any HTTPS host the tool picks, but only on the default port and without credentials in the URL.
        #expect(allowed("https://other.example.invalid:443/player.js", as: "script", by: rules, in: tool))
        for address in ["https://other.example.invalid:8443/player.js", "https://user@other.example.invalid/player.js",
                        "https://user:secret@other.example.invalid/player.js"] {
            for type in ["script", "raw", "media"] {
                #expect(!allowed(address, as: type, by: rules, in: tool))
            }
        }
        #expect(!allowed(player, as: "script", by: rules, in: "https://example.kaf.itslearning.com.invalid/"))
    }

    @Test func videoToolLaunchesOnlyInsideAFrame() throws {
        let policy = try #require(SiteMaterialPolicy(site: site))
        for address in [
            "https://platform.itslearning.com/LoginSSO.aspx?Signature=synthetic",
            "https://platform.itslearning.com/Lti/LtiLink.aspx?Signature=synthetic",
            "https://example.kaf.itslearning.com/browseandembed/index/media/entryid/0_synthetic",
            "about:blank",
            "about:srcdoc",
        ] {
            let url = try #require(URL(string: address))
            #expect(policy.permitsNavigation(to: url, mainFrame: false))
            #expect(!policy.permitsNavigation(to: url))
            #expect(!policy.isSignInURL(url))
        }
        for address in [
            "https://platform.itslearning.com/",
            "https://platform.itslearning.com/Settings.aspx",
            "http://example.kaf.itslearning.com/browseandembed",
            "https://example.kaf.itslearning.com.invalid/browseandembed",
            "https://kaf.itslearning.com/browseandembed",
            "https://kaltura.example.invalid/p/1/embed",
            "https://login.itslearning.com/",
            "about:blank#x",
            "about:config",
            "data:text/html,synthetic",
        ] {
            let url = try #require(URL(string: address))
            #expect(!policy.permitsNavigation(to: url, mainFrame: false))
        }
    }

    @Test func navigationSeparatesProviderFramesAndSignInFromMaterial() throws {
        let policy = try #require(SiteMaterialPolicy(site: site))
        let material = site.appending(path: "Materials/View.aspx")
        #expect(policy.permitsNavigation(to: material))
        #expect(!policy.isSignInURL(material))

        let entry = site.appending(path: "LoginSSO.aspx")
        #expect(policy.permitsNavigation(to: entry, signedEntry: entry))
        #expect(!policy.permitsNavigation(to: entry))
        #expect(!policy.isSignInURL(entry))

        for address in [
            "https://example.itslearning.com/Login.aspx",
            "https://example.itslearning.com/Login/SelectProvider",
            "https://example.itslearning.com/OAuth2/Authorize.aspx",
            "https://login.example.itslearning.com/",
            "https://login.itslearning.com/",
            "https://login.microsoftonline.com/",
            "https://accounts.google.com/",
        ] {
            let url = try #require(URL(string: address))
            #expect(policy.isSignInURL(url))
            #expect(!policy.permitsNavigation(to: url, signedEntry: url))
        }

        for address in [
            "https://www.youtube.com/embed/synthetic",
            "https://www.youtube-nocookie.com/embed/synthetic",
            "https://player.vimeo.com/video/synthetic",
            "https://example.hosted.panopto.com/Panopto/Pages/Embed.aspx?id=synthetic",
            "https://cdnapisec.kaltura.com/p/42/embedIframeJs",
            "https://player.kaltura.com/p/42/embedPlaykitJs",
            "https://web.microsoftstream.com/embed/video/synthetic",
            "https://example.sharepoint.com/_layouts/15/embed.aspx",
        ] {
            let url = try #require(URL(string: address))
            #expect(CourseMedia.providerAllows(url))
            #expect(!policy.permitsNavigation(to: url))
        }
    }

    @Test func viewerAndNativeScraperRecognizeTheSamePasswordInterstitial() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        let loader = HTMLLoader()
        let material = #"<section data-activity-description>Example material</section>"#
        let login = material + #"<form><input name="password" type="PaSsWoRd"></form>"#
        for (html, isLogin) in [(material, false), (login, true)] {
            try await loader.load(html, at: site.appending(path: "Materials/View.aspx"), in: view)
            let result = try await view.callAsyncJavaScript("return \(SiteMaterialPolicy.passwordCheck)",
                                                           contentWorld: .defaultClient)
            #expect(result as? Bool == isLogin)
            #expect((ActivityContent.body(in: Data(html.utf8)) == nil) == isLogin)
        }
    }

    /// The video tool's player offers fullscreen. The page and every frame must be allowed to enter it.
    @Test func siteViewAllowsElementFullscreen() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        SiteMaterialPolicy.configure(config.preferences)
        #expect(!config.preferences.javaScriptCanOpenWindowsAutomatically)
        let view = WKWebView(frame: .zero, configuration: config)
        try await HTMLLoader().load("<p>Example material</p>", at: site.appending(path: "Materials/View.aspx"), in: view)
        let result = try await view.callAsyncJavaScript("return document.fullscreenEnabled === true",
                                                       contentWorld: .defaultClient)
        #expect(result as? Bool == true)
    }

    @Test func sweepRemovesStagedAndRenamedPlaybackFiles() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let staging = directory.appending(path: FileAcquirer.playbackStagingDirectoryName)
        let attempt = staging.appending(path: UUID().uuidString)
        try files.createDirectory(at: attempt, withIntermediateDirectories: true)
        let bytes = Data([1, 2, 3])
        try bytes.write(to: attempt.appending(path: UUID().uuidString))
        try bytes.write(to: attempt.appending(path: UUID().uuidString).appendingPathExtension("mp4"))
        let unrelated = directory.appending(path: "KeepMe")
        try bytes.write(to: unrelated)

        #expect(AppModel.sweepTemporarySessionFolders(in: directory))
        #expect(!files.fileExists(atPath: staging.path))
        #expect(try Data(contentsOf: unrelated) == bytes)
        #expect(AppModel.sweepTemporarySessionFolders(in: directory))
    }

    private struct Rule: Decodable {
        struct Trigger: Decodable {
            let filter: String
            let types: [String]?
            let frames: [String]?

            enum CodingKeys: String, CodingKey {
                case filter = "url-filter"
                case types = "resource-type"
                case frames = "if-frame-url"
            }
        }

        let trigger: Trigger
        let action: [String: String]
    }

    /// `frame` is the URL of the frame making the request, matched by `if-frame-url`.
    private func allowed(_ url: String, as type: String, by rules: [Rule],
                         in frame: String = "https://example.itslearning.com/material") -> Bool {
        func matches(_ pattern: String, _ text: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        return rules.last { rule in
            (rule.trigger.types?.contains(type) ?? true) && matches(rule.trigger.filter, url)
                && (rule.trigger.frames?.contains { matches($0, frame) } ?? true)
        }?.action["type"] == "ignore-previous-rules"
    }

    private final class HTMLLoader: NSObject, WKNavigationDelegate {
        private var completion: CheckedContinuation<Void, any Error>?

        func load(_ html: String, at url: URL, in view: WKWebView) async throws {
            view.navigationDelegate = self
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                if view.loadHTMLString(html, baseURL: url) == nil { finish(URLError(.cannotLoadFromNetwork)) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(error) }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            finish(error)
        }

        private func finish(_ error: (any Error)?) {
            if let error { completion?.resume(throwing: error) } else { completion?.resume() }
            completion = nil
        }
    }
}
