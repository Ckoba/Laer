import Foundation
import LaerCore
import LaerFixtures
import Testing

@Suite struct ActivityMediaTests {
    private let site = URL(string: "https://example.itslearning.com")!

    @Test func selectsTheInnerActivityBeforeTheCourseShell() throws {
        let item = Resource(
            elementId: 11, elementType: "CustomActivity", title: "Sample task", courseId: 5,
            url: "/ContentArea/ContentArea.aspx?LocationID=5&LocationType=1&TextURL=%2FCustomActivity%2FCustomActivityOverview.aspx%3FCustomActivityId%3D42"
        )
        let requests = ActivityRoutes.overviewRequests(for: item, site: site)
        #expect(requests.count == 2)
        let overview = try #require(requests.first)
        #expect(overview.routeTemplate == "CustomActivity/CustomActivityOverview.aspx?CustomActivityId={id}")
        #expect(overview.query == [URLQueryItem(name: "CustomActivityId", value: "42")])
        let shell = try #require(requests.last)
        #expect(shell.query.first { $0.name == "TextURL" }?.value == overview.relativeURLString)
        #expect(ActivityRoutes.siteViewer(for: item, site: site)?.path == shell.path)

        let foreign = Resource(elementId: 11, elementType: "CustomActivity", title: "Sample task",
                               url: "https://example.itslearning.com.invalid/CustomActivity/CustomActivityOverview.aspx?CustomActivityId=42")
        #expect(ActivityRoutes.siteViewer(for: foreign, site: site) == nil)
        #expect(ActivityRoutes.overviewRequests(for: foreign, site: site).first?.query.first?.value == "11")
    }

    @Test(arguments: [
        ("https://example.itslearning.com", "42"),
        ("https://example.itslearning.com.invalid", "99"),
        ("https://example.itslearning.com:8443", "99"),
        ("http://example.itslearning.com", "99"),
    ])
    func selectsAbsoluteTextURLOnlyOnTheInstitutionOrigin(origin: String, expectedID: String) throws {
        let inner = "\(origin)/CustomActivity/CustomActivityOverview.aspx?CustomActivityId=42"
        var outer = URLComponents()
        outer.path = "/ContentArea/ContentArea.aspx"
        outer.queryItems = [URLQueryItem(name: "TextURL", value: inner)]
        let item = Resource(elementId: 99, elementType: "CustomActivity", title: "Sample task",
                            courseId: 5, url: outer.string)
        let requests = ActivityRoutes.overviewRequests(for: item, site: site)
        let overview = try #require(requests.first)
        #expect(overview.query == [URLQueryItem(name: "CustomActivityId", value: expectedID)])
        #expect(requests.last?.query.first { $0.name == "TextURL" }?.value == overview.relativeURLString)
    }

    @Test func refusesLoginAndUnexpectedHTML() throws {
        let item = Resource(elementId: 42, elementType: "CustomActivity", title: "Sample task", courseId: 5)
        let requests = ActivityRoutes.overviewRequests(for: item, site: site)
        let overview = try #require(requests.first)
        let shell = try #require(requests.last)
        let final = try #require(URL(string: overview.relativeURLString, relativeTo: site)?.absoluteURL)
        let data = Data("<div class='activity-description'>Read this.</div>".utf8)
        let html = ReadResponse(status: 200, contentType: "text/html; charset=utf-8", finalURL: final, body: data)
        #expect(ActivityRoutes.acceptsHTML(html, for: overview, site: site))
        #expect(ActivityRoutes.acceptsHTML(html, for: shell, site: site))

        var response = html
        // The course shell can also answer at its own address, for the activity asked for and no other.
        response.finalURL = try #require(URL(string: shell.relativeURLString, relativeTo: site)?.absoluteURL)
        #expect(ActivityRoutes.acceptsHTML(response, for: shell, site: site))
        response.finalURL = try #require(URL(
            string: shell.relativeURLString.replacingOccurrences(of: "42", with: "43"), relativeTo: site)?.absoluteURL)
        #expect(!ActivityRoutes.acceptsHTML(response, for: shell, site: site))
        response = html
        response.finalURL = site.appending(path: "Login.aspx")
        #expect(!ActivityRoutes.acceptsHTML(response, for: overview, site: site))
        response = html
        response.status = 403
        #expect(!ActivityRoutes.acceptsHTML(response, for: overview, site: site))
        response = html
        response.contentType = "application/json"
        #expect(!ActivityRoutes.acceptsHTML(response, for: overview, site: site))
        #expect(ActivityContent.body(in: Data("<input type='password'><div class='activity-description'>Login</div>".utf8)) == nil)
        #expect(ActivityContent.body(in: Data("<iframe src='/CustomActivity/CustomActivityOverview.aspx?CustomActivityId=42'></iframe>".utf8)) == nil)
    }

    @Test func extractsTheDescriptionAndVideoSourcesWithoutCourseChrome() throws {
        let html = Data("""
        <html><body><nav>Synthetic course menu</nav><form>
        <div id="SampleDescription">
          <p>Read <strong>this</strong>.</p>
          <video controls><source src="/media/primary.mp4?x=1&amp;y=2" type="video/mp4">
          <source src="../media/alternate.mov" type="video/quicktime"></video>
          <div class="itsl-rich-text"><p>Then answer the question.</p></div>
        </div></form></body></html>
        """.utf8)
        let markup = try #require(ActivityContent.body(in: html))
        let blocks = RichText.blocks(fromHTML: markup)
        #expect(RichText.lines(blocks) == ["Read this.", "Then answer the question."])
        #expect(blocks.contains(.media(sources: ["/media/primary.mp4?x=1&y=2", "../media/alternate.mov"], kind: .video)))
        let shape = try #require(ActivityContent.diagnosticShape(in: html))
        #expect(shape.contains("video: 1"))
        #expect(!shape.contains("SampleDescription"))
        #expect(!shape.contains("primary.mp4"))
        #expect(!shape.contains("Read"))
    }

    @Test func richTextKeepsMediaOrderAndGroupsAlternates() {
        let html = """
        <p>Before</p>
        <video src="/media/first.mp4"><source src="/media/second.mp4">Video fallback</video>
        <!-- <video src="/media/ignored.mp4"></video> -->
        <audio src="/media/example.m4a"></audio>
        <iframe src="/media/example.mp4"></iframe>
        <p>After</p>
        """
        #expect(RichText.blocks(fromHTML: html) == [
            .paragraph([RichRun(text: "Before")]),
            .media(sources: ["/media/first.mp4", "/media/second.mp4"], kind: .video),
            .media(sources: ["/media/example.m4a"], kind: .audio),
            .embed(source: "/media/example.mp4"),
            .paragraph([RichRun(text: "After")]),
        ])
    }

    /// An activity whose video is an external tool embeds itslearning's launch proxy. Only the site view can launch it.
    @Test func recognizesTheSiteToolEmbed() throws {
        let base = site.appending(path: "CustomActivity/CustomActivityOverview.aspx")
        let body = """
        <p>Before</p><div class="extension"><div class="ccl-ext-iframe-loader lti-content-wrapper">
        <iframe src="/Editor/LtiDeepLinkingOpenProxy.aspx?ExtensionId=1&amp;Hash=synthetic"></iframe></div></div>
        """
        #expect(ActivityRoutes.embedsSiteTool(body, base: base, site: site))
        #expect(ActivityRoutes.embedsSiteTool(
            #"<iframe src="https://example.itslearning.com/editor/ltideeplinkingopenproxy.aspx?Hash=synthetic"></iframe>"#,
            base: base, site: site))
        for other in [
            #"<iframe src="https://example.itslearning.com.invalid/Editor/LtiDeepLinkingOpenProxy.aspx"></iframe>"#,
            #"<iframe src="http://example.itslearning.com/Editor/LtiDeepLinkingOpenProxy.aspx"></iframe>"#,
            #"<iframe src="https://www.youtube-nocookie.com/embed/synthetic"></iframe>"#,
            #"<iframe src="/Editor/Other.aspx"></iframe>"#,
            #"<a href="/Editor/LtiDeepLinkingOpenProxy.aspx">Link</a>"#,
            "<p>Only text</p>",
        ] {
            #expect(!ActivityRoutes.embedsSiteTool(other, base: base, site: site))
        }
    }

    @Test func selectsDirectMediaAllowlistedEmbedsAndFallback() throws {
        let base = site.appending(path: "CustomActivity/CustomActivityOverview.aspx")
        let file = try #require(URL(string: "https://example.itslearning.com/media/example.mp4"))
        #expect(CourseMedia.direct(sources: ["../media/example.mp4", "blob:example", "http://example.itslearning.com/video"],
                                   kind: .video, base: base, site: site) == .file(sources: [file], kind: .video))
        #expect(CourseMedia.embedded(file.absoluteString, base: base, site: site) == .file(sources: [file], kind: .video))
        #expect(CourseMedia.direct(sources: ["//example.itslearning.com.invalid/media/example.mp4"],
                                   kind: .video, base: base, site: site) == .unavailable)
        let embed = try #require(URL(string: "https://www.youtube-nocookie.com/embed/synthetic"))
        #expect(CourseMedia.embedded(embed.absoluteString, base: base, site: site) == .provider(embed))
        for unsupported in [
            "https://www.youtube-nocookie.com.invalid/embed/synthetic",
            "https://www.youtube.com/watch?v=synthetic",
            "https://www.youtube.com:8443/embed/synthetic",
            "https://account@www.youtube.com/embed/synthetic",
            "http://www.youtube.com/embed/synthetic",
            "",
        ] {
            #expect(CourseMedia.embedded(unsupported, base: base, site: site) == .unavailable)
        }
    }

    @Test func genericMaterialsCanOpenTheSignedViewerAfterThePagesAPIRefusesThem() throws {
        for kind in ["Discussion", "LearningPath", "Note", "LearningToolElement"] {
            let material = Resource(elementId: 42, elementType: kind, title: "Sample", url: "/Materials/View.aspx")
            #expect(ActivityRoutes.overviewRequests(for: material, site: site).isEmpty)
            #expect(ActivityRoutes.siteViewer(for: material, site: site)?.path == "/Materials/View.aspx")
        }
        for error: APIError in [.forbidden, .notFound, .server(status: 500), .notJSON, .schema("shape")] {
            #expect(ActivityRoutes.shouldUseViewer(after: error))
        }
        for error: APIError in [.signedOut, .offline, .throttled(retryAfter: nil)] {
            #expect(!ActivityRoutes.shouldUseViewer(after: error))
        }
        let login = site.appending(path: "Login.aspx")
        let provider = try #require(URL(string: "https://player.vimeo.com/video/synthetic"))
        #expect(!ActivityRoutes.permitsViewerNavigation(login, site: site, mainFrame: true))
        #expect(!ActivityRoutes.permitsViewerNavigation(provider, site: site, mainFrame: true))
        #expect(ActivityRoutes.permitsViewerNavigation(provider, site: site, mainFrame: false))
    }

    /// The overview is one of the site's own pages: it goes to the website session, never with the token.
    @Test func overviewReadsArePagesTheTokenNeverCarries() async throws {
        let item = Resource(elementId: 42, elementType: "CustomActivity", title: "Sample task", courseId: 5)
        let requests = ActivityRoutes.overviewRequests(for: item, site: site)
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.accept == .page })

        let tokens = OAuthTokens(accessToken: "synthetic-access", refreshToken: "synthetic-refresh", expiresAt: .distantFuture)
        let bearer = BearerTransport(baseURL: site, box: TokenBox(tokens: tokens))
        for request in requests {
            await #expect(throws: APIError.signedOut) { try await bearer.send(request) }
        }
    }
}
