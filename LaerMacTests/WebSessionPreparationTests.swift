import Foundation
import LaerCore
import LaerFixtures
import Testing
import WebKit
@testable import Laer

/// Getting the website session's page ready for reads, with real WebKit navigations and no network.
@MainActor
struct WebSessionPreparationTests {
    /// Answers the sign-in link as the site does, by ending on the small page. The load it replaces ends first, as
    /// when two loads overlap.
    private final class PageView: WKWebView {
        var loads = 0

        override func load(_ request: URLRequest) -> WKNavigation? {
            loads += 1
            _ = loadSimulatedRequest(request, responseHTML: "<p>Replaced</p>")
            let page = FixtureResponses.site.baseURL.appending(path: "robots.txt")
            return loadSimulatedRequest(URLRequest(url: page), responseHTML: "<p>Ready</p>")
        }
    }

    private func make() -> (WebSession, PageView, ItslearningClient) {
        let session = WebSession(site: FixtureResponses.site)
        let view = PageView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = session
        session.webView = view
        let link = FixtureResponses.site.baseURL.appending(path: "sso").absoluteString
        let client = ItslearningClient(transport: RecordingTransport(routes: ["sso/url/v1": #"{"Url": "\#(link)"}"#]))
        return (session, view, client)
    }

    @Test func overlappingPreparationsShareOneLoadAndWaitForItsEnd() async {
        let (session, view, client) = make()
        async let startup: Void = session.prepareFileSession(client: client)
        async let activity: Void = session.prepareFileSession(client: client)
        _ = await (startup, activity)
        #expect(view.loads == 1)
        #expect(session.hasFileSession)
        #expect(!view.isLoading, "The wait ended with the load that was replaced")
    }

    /// A file's own sign-in makes the session without this view, which then still has no page to read from.
    @Test func aSessionMadeByAFileStillGetsItsPage() async {
        let (session, view, client) = make()
        session.noteFileSession(ifCurrent: session.fileSessionRevision)
        #expect(!session.isOnSiteOrigin)
        await session.prepareFileSession(client: client)
        #expect(session.isOnSiteOrigin)
        await session.prepareFileSession(client: client)
        #expect(view.loads == 1)
    }
}
