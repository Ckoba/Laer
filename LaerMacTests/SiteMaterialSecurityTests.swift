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

    /// A login page answered in place of an activity is never read as the activity.
    @Test func activityReaderRefusesAPasswordPage() {
        let material = #"<section data-activity-description>Example material</section>"#
        let login = material + #"<form><input name="password" type="PaSsWoRd"></form>"#
        #expect(ActivityContent.body(in: Data(material.utf8)) != nil)
        #expect(ActivityContent.body(in: Data(login.utf8)) == nil)
    }

    enum Mover: CaseIterable {
        case app, page, siteFrame, embed, sandboxedEmbed
        var isTrusted: Bool { self != .embed && self != .sandboxedEmbed }
    }

    /// Laer, the page and itslearning's own frames may move the page to an address that names a file. An embedded tool
    /// may not move it at all, and the lookup goes on where it was.
    @Test(arguments: Mover.allCases) func onlyTrustedFramesMoveTheResolversPage(mover: Mover) async throws {
        let (found, _) = try await resolve(movedBy: mover, to: "https://example.itslearning.com/viewer?FileDownloadUrl=https://example.itslearning.com/moved.pdf")
        #expect(found?.lastPathComponent == (mover.isTrusted ? "moved.pdf" : "own.pdf"))
    }

    /// A course page that sends the lookup on to another site gives that site no say in which file is fetched, neither by
    /// its address nor by a link on its page.
    @Test(arguments: [Mover.page, .siteFrame], ["fixture://tool/?FileDownloadUrl=https://example.itslearning.com/chosen.pdf", "fixture://tool/"])
    func anotherSiteNamesNoFile(mover: Mover, address: String) async throws {
        let (found, _) = try await resolve(movedBy: mover, to: address)
        #expect(found?.lastPathComponent == "own.pdf")
    }

    /// itslearning's other hosts, where its viewers and files are, still name the file.
    @Test func anotherItslearningHostStillNamesTheFile() async throws {
        let (found, _) = try await resolve(
            movedBy: .page, to: "https://resource.itslearning.com/viewer?FileDownloadUrl=https://files.itslearning.com/moved.pdf")
        #expect(found?.lastPathComponent == "moved.pdf")
    }

    /// WebKit on macOS 14 and early macOS 15 names no source for a load Laer starts, and that load has to go through.
    @Test func aLoadWithoutASourceFrameIsLaersOwn() {
        #expect(FileAcquirer.isTrustedFrame(nil, site: site))
    }

    /// The website's own sign-in page ends the session. A tool that names that address ends nothing.
    @Test(arguments: [Mover.page, .sandboxedEmbed]) func onlyThePageItselfReachesTheSignInPage(mover: Mover) async throws {
        let (found, sawSignInPage) = try await resolve(movedBy: mover, to: "https://example.itslearning.com/Login.aspx")
        #expect(found?.lastPathComponent == (mover.isTrusted ? nil : "own.pdf"))
        #expect(sawSignInPage == mover.isTrusted)
    }

    /// Runs the real lookup, its script included, on a page where `mover` moves the page to `target`. Half a second
    /// later the page, if it is still there, shows its own download link.
    private func resolve(movedBy mover: Mover, to target: String) async throws -> (found: URL?, sawSignInPage: Bool) {
        let move = "<script>setTimeout(() => parent.postMessage('tried', '*'), 500);top.location.href='\(target)'</script>"
        // Encoded, so the tool's own address names no file.
        let tool = "data:text/html;base64," + Data(move.utf8).base64EncodedString()
        let part = switch mover {
        case .app, .page: move
        case .siteFrame: "<iframe srcdoc=\"\(move)\"></iframe>"
        case .embed: "<iframe src='\(tool)'></iframe>"
        case .sandboxedEmbed: "<iframe sandbox='allow-scripts allow-top-navigation' src='\(tool)'></iframe>"
        }
        let html = """
            <body><script>addEventListener('message', () => {
                const own = document.createElement('a');
                own.href = 'https://example.itslearning.com/download/own.pdf';
                document.body.append(own);
            })</script>\(part)</body>
            """
        let session = WebSession(site: Site(shortName: "example", title: "Example", baseURL: site, customerId: 1))
        let acquirer = FileAcquirer(session: session, client: ItslearningClient(transport: FixtureTransport()))
        acquirer.usingExistingSession = true
        let resolver = await FileAcquirer.makeResolverView(in: session.dataStore)
        let configuration = resolver.configuration
        configuration.setURLSchemeHandler(ToolPages(), forURLScheme: "fixture")
        let view = OfflinePage(frame: .zero, configuration: configuration)
        if mover != .app { view.html = html }
        let start = try #require(URL(string: mover == .app ? target : "https://example.itslearning.com/Materials/View.aspx"))
        let found = try await acquirer.resolveFileURL(viewer: start, in: view, timeout: .seconds(10))
        return (found, acquirer.sawSignInPage)
    }

    /// Shows `html` for the address it is asked to load, so no request leaves the Mac.
    private final class OfflinePage: WKWebView {
        var html: String?
        override func load(_ request: URLRequest) -> WKNavigation? {
            guard let html else { return super.load(request) }
            return loadHTMLString(html, baseURL: request.url)
        }
    }

    /// Another site, whose page links a file of the institution's.
    private final class ToolPages: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: 0, textEncodingName: "utf-8"))
            task.didReceive(Data("<a href='https://example.itslearning.com/download/chosen.pdf'>Moved</a>".utf8))
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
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
