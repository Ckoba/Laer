import Foundation
import LaerCore
import Testing

/// The reader's native, Site view or website choice for each item and answer. Every value is synthetic.
@Suite struct ReaderRouteTests {
    private let site = URL(string: "https://example.itslearning.com")!

    private func item(_ type: String, url: String? = nil, contentUrl: String? = nil, courseId: Int? = 11) -> Resource {
        Resource(elementId: 801, elementType: type, title: "Sample item", courseId: courseId, url: url, contentUrl: contentUrl)
    }

    @Test func choosesTheSiteViewOnlyForTheInstitutionsOwnPage() {
        let note = ReaderRoute(resource: item("Note", url: "/Note/View_Note.aspx?NoteID=801"), site: site)
        #expect(note.siteView?.absoluteString == "https://example.itslearning.com/Note/View_Note.aspx?NoteID=801")
        #expect(note.website == note.siteView)
        #expect(!note.readsActivity)

        let elsewhere = ReaderRoute(resource: item("WebLink", url: "https://tool.example.net/launch/801"), site: site)
        #expect(elsewhere.siteView == nil)
        #expect(elsewhere.website?.host() == "tool.example.net")

        let fromContent = ReaderRoute(resource: item("WebLink", url: "https://tool.example.net/a", contentUrl: "/Page/801"), site: site)
        #expect(fromContent.siteView?.path == "/Page/801")

        let plainHTTP = ReaderRoute(resource: item("Note", url: "http://example.itslearning.com/Note/801"), site: site)
        #expect(plainHTTP.siteView == nil)
        #expect(plainHTTP.website?.scheme == "http")

        for path in ["/", "/restapi/personal/pages/801/v1", "/login.aspx", "/Logout.aspx"] {
            #expect(ReaderRoute(resource: item("Note", url: path), site: site).siteView == nil, "\(path)")
        }

        let bare = ReaderRoute(resource: item("SomethingNew"), site: site)
        #expect(bare.siteView == nil && bare.website == nil)

        let signedOut = ReaderRoute(resource: item("Note", url: "/Note/View_Note.aspx?NoteID=801"), site: nil)
        #expect(signedOut.siteView == nil && signedOut.website == nil)
    }

    @Test func anActivityAlwaysHasItsSiteViewOnTheInstitution() {
        let bare = ReaderRoute(resource: item("CustomActivity"), site: site)
        #expect(bare.readsActivity)
        #expect(bare.siteView?.path == "/ContentArea/ContentArea.aspx")
        let outside = ReaderRoute(resource: item("CustomActivity", courseId: nil), site: site)
        #expect(outside.siteView?.path == "/CustomActivity/CustomActivityOverview.aspx")
        let elsewhere = ReaderRoute(resource: item("CustomActivity", url: "https://tool.example.net/launch/801"), site: site)
        #expect(elsewhere.siteView?.host() == "example.itslearning.com")
        #expect(elsewhere.website == elsewhere.siteView)
    }

    @Test func eachProgressHasOneContent() throws {
        typealias Progress = ReaderRoute.Progress
        let note = ReaderRoute(resource: item("Note", url: "/Note/801"), site: site)
        let viewer = try #require(note.siteView)
        #expect(note.content(Progress()) == .status)
        #expect(note.content(Progress(hasPage: true)) == .page)
        #expect(note.content(Progress(siteViewRequested: true, hasPage: true)) == .siteView(viewer))
        for error in [APIError.notFound, .forbidden, .server(status: 500), .notJSON, .schema("x")] {
            #expect(note.content(Progress(pageError: error)) == .siteView(viewer))
            #expect(note.content(Progress(hasPage: true, pageError: error)) == .page)
        }
        for error in [APIError.signedOut, .offline, .throttled(retryAfter: nil), .unexpectedStatus(418)] {
            #expect(note.content(Progress(pageError: error)) == .status)
        }

        let link = ReaderRoute(resource: item("WebLink", url: "https://tool.example.net/launch/801"), site: site)
        let website = try #require(link.website)
        #expect(link.content(Progress(pageError: .notFound)) == .website(website))
        #expect(link.content(Progress(siteViewRequested: true)) == .status)

        let bare = ReaderRoute(resource: item("SomethingNew"), site: site)
        #expect(bare.content(Progress(pageError: .notFound)) == .status)

        let activity = ReaderRoute(resource: item("CustomActivity"), site: site)
        let shell = try #require(activity.siteView)
        #expect(activity.content(Progress()) == .loading)
        #expect(activity.content(Progress(hasActivity: true)) == .activity)
        #expect(activity.content(Progress(hasActivity: true, triedActivity: true)) == .activity)
        #expect(activity.content(Progress(triedActivity: true)) == .siteView(shell))
        #expect(activity.content(Progress(triedActivity: true, hasPage: true)) == .page)
        #expect(activity.content(Progress(siteViewRequested: true, hasActivity: true)) == .siteView(shell))
    }

    @Test func anEmbeddedSiteToolOpensTheSiteViewFirst() {
        let route = ReaderRoute(resource: item("CustomActivity"), site: site)
        let base = site.appending(path: "CustomActivity/CustomActivityOverview.aspx")
        #expect(route.opensSiteViewFirst(activityHTML: "<iframe src='/Editor/LtiDeepLinkingOpenProxy.aspx?x=1'></iframe>", base: base))
        #expect(!route.opensSiteViewFirst(activityHTML: "<p>Read this.</p>", base: base))
        #expect(!ReaderRoute(resource: item("CustomActivity"), site: nil)
            .opensSiteViewFirst(activityHTML: "<iframe src='/Editor/LtiDeepLinkingOpenProxy.aspx?x=1'></iframe>", base: base))
    }
}
