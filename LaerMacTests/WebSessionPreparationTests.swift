import Foundation
import LaerCore
import LaerFixtures
import Testing
import WebKit
@testable import Laer

/// Getting the website session's page ready for reads. The loads and their ends are given by hand: WebKit's own can take
/// minutes on a busy Mac, or never be told of.
@MainActor
struct WebSessionPreparationTests {
    /// Answers the sign-in link as the site does, by ending on the small page. The load it replaces ends first, as
    /// when two loads overlap, with the page's address already in place.
    private final class PageView: WKWebView {
        weak var session: WebSession?
        var loads = 0
        /// How the page's own load ends.
        var error: URLError?
        private var address: URL?
        override var url: URL? { address }

        override func load(_ request: URLRequest) -> WKNavigation? {
            loads += 1
            // WebKit alone can make a navigation. What becomes of these is not listened to.
            let replaced = loadHTMLString("", baseURL: nil), page = loadHTMLString("", baseURL: nil)
            Task {
                address = FixtureResponses.site.baseURL.appending(path: "robots.txt")
                session?.webView(self, didFinish: replaced)
                if let error { session?.webView(self, didFail: page, withError: error) } else { session?.webView(self, didFinish: page) }
            }
            return page
        }
    }

    private func make() -> (WebSession, PageView, ItslearningClient) {
        let session = WebSession(site: FixtureResponses.site)
        let view = PageView(frame: .zero, configuration: WKWebViewConfiguration())
        view.session = session
        session.webView = view
        let link = FixtureResponses.site.baseURL.appending(path: "sso").absoluteString
        let client = ItslearningClient(transport: RecordingTransport(routes: ["sso/url/v1": #"{"Url": "\#(link)"}"#]))
        return (session, view, client)
    }

    @Test func overlappingPreparationsShareOneLoad() async {
        let (session, view, client) = make()
        async let startup: Void = session.prepareFileSession(client: client)
        async let activity: Void = session.prepareFileSession(client: client)
        _ = await (startup, activity)
        #expect(view.loads == 1)
        #expect(session.hasFileSession)
    }

    @Test func aLoadThatFailedMakesNoSession() async {
        let (session, view, client) = make()
        view.error = URLError(.networkConnectionLost)
        await session.prepareFileSession(client: client)
        #expect(session.isOnSiteOrigin)
        #expect(!session.hasFileSession, "The wait ended with the load that was replaced")
        #expect(session.needsPreparation)

        view.error = nil
        await session.prepareFileSession(client: client)
        #expect(session.hasFileSession, "The next one is tried afresh")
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
