import Foundation
import Testing
@testable import LaerCore
import LaerFixtures

@Suite struct ResponseValidationTests {
    @Test func loginPageWithStatus200IsSignedOut() {
        let response = ReadResponse(status: 200, contentType: "text/html", body: Data("<html>".utf8))
        #expect(throws: APIError.signedOut) { try response.validatedJSON() }
    }

    @Test func redirectIsSignedOut() {
        let response = ReadResponse(status: 302, contentType: "text/html", body: Data())
        #expect(throws: APIError.signedOut) { try response.validatedJSON() }
    }

    @Test func throttlingKeepsRetryAfter() {
        let response = ReadResponse(status: 429, contentType: "application/json", retryAfter: 30, body: Data())
        #expect(throws: APIError.throttled(retryAfter: 30)) { try response.validatedJSON() }
    }
}

@Suite struct ClientDecodingTests {
    @Test func emptyCourseListIsValidAndComplete() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"EntityArray":[],"Total":0,"CurrentPageIndex":0,"PageSize":100}"#)
        })
        let result = try await client.allCourses()
        #expect(result.items.isEmpty)
        #expect(result.isComplete)
    }

    @Test func invalidEnvelopeIsSchemaErrorNotEmpty() async {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in .json(#"{"Unexpected":true}"#) })
        await #expect {
            try await client.allCourses()
        } throws: { error in
            guard case APIError.schema = error else { return false }
            return true
        }
    }

    @Test func pagingFollowsTotal() async throws {
        let transport = RecordingTransport(fallback: nil) { request in
            let index = request.query.first { $0.name == "PageIndex" }?.value ?? "0"
            return .json(#"{"EntityArray":[{"CourseId":\#(index),"Title":"Course \#(index)"}],"Total":2,"CurrentPageIndex":\#(index),"PageSize":1}"#)
        }
        let result = try await ItslearningClient(transport: transport).allCourses()
        #expect(result.items.map(\.courseId) == [0, 1])
        #expect(result.isComplete)
        #expect(transport.requests.map { $0.query.first { $0.name == "PageIndex" }?.value } == ["0", "1"])
    }

    @Test func laterPageFailureFailsTheWholeRead() async {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { request in
            let index = request.query.first { $0.name == "PageIndex" }?.value ?? "0"
            if index == "1" { return .json("{}", status: 500) }
            return .json(#"{"EntityArray":[{"CourseId":1,"Title":"A"}],"Total":2,"CurrentPageIndex":0,"PageSize":1}"#)
        })
        await #expect(throws: APIError.server(status: 500)) { try await client.allCourses() }
    }

    @Test func aShortPageWithMoreReportedItemsDoesNotEndTheRead() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { request in
            let index = request.query.first { $0.name == "PageIndex" }?.value ?? "0"
            return .json(#"{"EntityArray":[{"CourseId":\#(index),"Title":"Course \#(index)"}],"Total":2,"CurrentPageIndex":\#(index),"PageSize":100}"#)
        })
        let result = try await client.allCourses()
        #expect(result.isComplete)
        #expect(result.items.map(\.courseId) == [0, 1])
    }

    @Test func anEmptyPageBeforeTheReportedTotalIsIncomplete() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"EntityArray":[],"Total":2,"CurrentPageIndex":0,"PageSize":100}"#)
        })
        let result = try await client.allCourses()
        #expect(!result.isComplete)
    }

    @Test func safetyCapReportsIncomplete() async throws {
        let transport = RecordingTransport(fallback: nil) { request in
            let index = request.query.first { $0.name == "PageIndex" }?.value ?? "0"
            return .json(#"{"EntityArray":[{"CourseId":\#(index),"Title":"A"}],"Total":100000,"CurrentPageIndex":\#(index),"PageSize":1}"#)
        }
        let result = try await ItslearningClient(transport: transport).allCourses()
        #expect(transport.requests.count == ItslearningClient.pageLimit)
        #expect(result.items.count == ItslearningClient.pageLimit)
        #expect(!result.isComplete)
    }

    @Test func resourcesUseNestedEnvelopeAndKeepUnknownTypes() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"Resources":{"EntityArray":[{"Title":"Notes","ElementId":5,"ElementType":"SomethingNew"},{"Title":"Week 1","ElementId":5,"ElementType":"Folder"}],"Total":2,"CurrentPageIndex":0,"PageSize":100},"AddElementUrl":""}"#)
        })
        let result = try await client.rootResources(courseId: 1)
        #expect(result.items.count == 2)
        #expect(result.items[0].id != result.items[1].id)
        #expect(result.items[1].isFolder)
        #expect(!result.items[0].isFolder)
    }

    @Test func courseSearchUsesTheDocumentedQueryAndReportsTruncation() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { request in
            #expect(request.path == "/restapi/personal/courses/17/resources/search/v1")
            #expect(request.query.map(\.name) == ["locationType", "searchText"])
            #expect(request.query.map(\.value) == ["1", "CO2 & øvelse"])
            return .json(#"{"Resources":{"EntityArray":[{"Title":"Notes","ElementId":5,"ElementType":"Folder"}],"Total":2,"CurrentPageIndex":0,"PageSize":1}}"#)
        })
        let result = try await client.searchResources(courseId: 17, text: "CO2 & øvelse")
        #expect(result.items.map(\.elementId) == [5])
        #expect(!result.isComplete)
    }

    /// Servers read a bare "+" in a query as a space.
    @Test func aPlusSignInAQueryIsEscaped() {
        let query = [URLQueryItem(name: "searchText", value: "C++ & x")]
        #expect(ReadRequest(path: "/a", query: query, routeTemplate: "a").relativeURLString == "/a?searchText=C%2B%2B%20%26%20x")
        #expect(WriteRequest(method: .post, path: "/a", query: query, routeTemplate: "a").relativeURLString
            == "/a?searchText=C%2B%2B%20%26%20x")
    }

    @Test func missingDeadlineStaysMissing() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"EntityArray":[{"TaskId":1,"Title":"A","Deadline":null,"LocationId":7},{"TaskId":2,"Title":"B","Deadline":"2030-01-02T03:04:05Z"}],"Total":2,"CurrentPageIndex":0,"PageSize":100}"#)
        })
        let tasks = try await client.tasks().items
        #expect(tasks[0].deadline == nil)
        #expect(tasks[0].courseId == 7)
        #expect(tasks[1].deadline != nil)
    }

    @Test func plansUseCamelCaseEnvelope() async throws {
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"entityArray":[{"id":3,"title":"Week 1","start":"2030-01-02T03:04:05Z","stop":null,"elements":[{"id":9,"title":"Notes","isResource":true}],"topic":{"id":1,"name":"Intro"}}],"total":1,"currentPageIndex":0,"pageSize":100}"#)
        }, profileTimeZone: .gmt)
        let plans = try await client.plans(courseId: 1)
        #expect(plans.isComplete)
        #expect(plans.items[0].planId == 3)
        #expect(plans.items[0].stop == nil)
        #expect(plans.items[0].elements?.first?.id == 9)
        #expect(plans.items[0].topic?.id == 1)
        #expect(plans.items[0].topic?.name == "Intro")
    }

    /// The plans route writes the profile zone's wall clock with a `+00:00` suffix, unlike the
    /// calendar routes' true UTC `Z`. A 14:00 lecture must stay 14:00 in winter and in summer.
    @Test func planTimesAreProfileWallClock() async throws {
        let zone = try #require(Person(personId: 1, timeZoneId: "Central European Standard Time").timeZone)
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"entityArray":[{"id":1,"start":"2030-01-10T14:00:00+00:00","stop":"2030-01-10T15:45:00+00:00"},{"id":2,"start":"2030-06-13T14:00:00+00:00","stop":null}],"total":2,"currentPageIndex":0,"pageSize":100}"#)
        }, profileTimeZone: zone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let plans = try await client.plans(courseId: 1).items
        let times = plans.flatMap { [$0.start, $0.stop] }.compactMap { $0 }.map { calendar.dateComponents([.hour, .minute], from: $0) }
        #expect(times.map(\.hour) == [14, 15, 14])
        #expect(times.map(\.minute) == [0, 45, 0])
    }

    /// A wall-clock time inside a spring-forward gap still decodes instead of failing the whole page.
    @Test func planTimeInsideDaylightSavingGapStillDecodes() async throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in
            .json(#"{"entityArray":[{"id":1,"start":"2027-03-28T02:30:00+00:00","stop":"2027-03-28T04:00:00+00:00"}],"total":1,"currentPageIndex":0,"pageSize":100}"#)
        }, profileTimeZone: zone)
        let plans = try await client.plans(courseId: 1).items
        let start = try #require(plans.first?.start)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        #expect(calendar.component(.day, from: start) == 28)
        #expect(calendar.component(.hour, from: start) == 3)
    }
}

@Suite struct DateParsingTests {
    @Test(arguments: ["2030-01-02T03:04:05Z", "2030-01-02T03:04:05.123Z", "2030-01-02T03:04:05", "2030-01-02T03:04:05.123"])
    func acceptsObservedForms(_ text: String) {
        #expect(APIDate.parse(text, zonelessIn: .gmt) != nil)
    }

    @Test func zonelessTimestampsUseLocalTimeZoneWhileZStaysUTC() throws {
        let cet = try #require(TimeZone(secondsFromGMT: 3600))
        let localDate = try #require(APIDate.parse("2030-01-02T16:00:00", zonelessIn: cet))
        let utcDate = try #require(APIDate.parse("2030-01-02T15:00:00Z", zonelessIn: cet))
        #expect(localDate == utcDate)
    }

    @Test func rejectsPlainText() {
        #expect(APIDate.parse("tomorrow", zonelessIn: .gmt) == nil)
    }
}

@Suite struct CookieScopeTests {
    private func cookie(_ domain: String) -> HTTPCookie {
        HTTPCookie(properties: [.domain: domain, .path: "/", .name: "a", .value: "b", .secure: "TRUE"])!
    }

    @Test func excludesIdentityProviderCookies() {
        let cookies = [cookie("example.itslearning.com"), cookie(".itslearning.com"), cookie("login.example.net"), cookie("other.itslearning.com")]
        let kept = CookieScope.filter(cookies, forHosts: ["example.itslearning.com"])
        #expect(kept.map(\.domain) == ["example.itslearning.com", ".itslearning.com"])
    }

    @Test func excludesLookAlikeAndForeignDomains() {
        let cookies = [
            cookie("evilitslearning.com"), cookie(".evilitslearning.com"), cookie(".example.itslearning.com.evil.test"),
            cookie("itslearning.com.evil.test"), cookie(".evil.test"), cookie("login.itslearning.com"),
            cookie(".resource.itslearning.com"), cookie("127.0.0.1"),
        ]
        #expect(CookieScope.filter(cookies, forHosts: ["example.itslearning.com"]).isEmpty)
        #expect(CookieScope.filter(cookies, forHosts: ["resource.itslearning.com"]).map(\.domain) == [".resource.itslearning.com"])
    }

    @Test func keepsCookiesForEachListedHost() {
        let cookies = [cookie("example.itslearning.com"), cookie("resource.itslearning.com"), cookie("other.itslearning.com")]
        let kept = CookieScope.filter(cookies, forHosts: ["example.itslearning.com", "resource.itslearning.com"])
        #expect(kept.map(\.domain) == ["example.itslearning.com", "resource.itslearning.com"])
    }
}

@Suite struct PlainTextTests {
    @Test func stripsMarkup() {
        #expect(PlainText.from("<p>One &amp; two</p><p>Three</p>") == "One & two\nThree")
    }
}

@Suite struct SiteSearchTests {
    private static func site(_ short: String, _ title: String, id: Int) -> Site {
        Site(shortName: short, title: title, baseURL: URL(string: "https://\(short).itslearning.com")!, customerId: id)
    }

    private let sites = [
        site("northcollege", "North College of Engineering", id: 1),
        site("eastuni", "Østby University", id: 2),
        site("west", "University of Westvale", id: 3),
        site("uni", "Unified Schools", id: 4),
    ]

    @Test func matchesNameIgnoringCaseAndAccents() {
        #expect(SiteDirectory.search("ostby", in: sites).map(\.customerId) == [2])
    }

    @Test func everyWordMustMatch() {
        #expect(SiteDirectory.search("university westvale", in: sites).map(\.customerId) == [3])
    }

    @Test func exactShortNameRanksFirstThenPrefixes() {
        #expect(SiteDirectory.search("uni", in: sites).map(\.customerId) == [4, 3, 2])
    }

    @Test func emptyQueryHasNoSuggestions() {
        #expect(SiteDirectory.search("  ", in: sites).isEmpty)
    }

}

@Suite struct SiteDirectoryTests {
    private static func entry(_ short: String, _ address: String, id: Int) -> String {
        #"{"CustomerId":\#(id),"Title":"Example \#(id)","ShortName":"\#(short)","BaseUrl":"\#(address)","CountryCode":"XX"}"#
    }

    @Test func listKeepsOnlyHttpsItslearningHosts() async throws {
        let entries = [
            Self.entry("example", "https://example.itslearning.com", id: 1),
            Self.entry("plain", "http://plain.itslearning.com", id: 2),
            Self.entry("lookalike", "https://itslearning.com.example.org", id: 3),
            Self.entry("other", "https://example.org", id: 4),
        ]
        let transport = RecordingTransport(routes: ["sites/all/v1": #"{"EntityArray":[\#(entries.joined(separator: ","))]}"#])
        let sites = try await SiteDirectory(transport: transport).allSites()
        #expect(sites.map(\.shortName) == ["example"])
        #expect(transport.requests.map(\.path) == ["/restapi/sites/all/v1"])
    }

    @Test func shortNameResolvesToItsSite() async throws {
        let transport = RecordingTransport(routes: ["sites/shortnames/{name}/v1": Self.entry("example", "https://example.itslearning.com", id: 7)])
        let site = try await SiteDirectory(transport: transport).site(shortName: "  example\n")
        #expect(site.baseURL == URL(string: "https://example.itslearning.com"))
        #expect(site.customerId == 7)
        #expect(transport.requests.map(\.path) == ["/restapi/sites/shortnames/example/v1"])
    }

    @Test(arguments: [
        ("demo-campus.main", "demo%2Dcampus%2Emain"),
        ("démo / lab%", "d%C3%A9mo%20%2F%20lab%25"),
    ])
    func shortNameIsEncodedOnceInTheOutboundURL(_ shortName: String, _ encodedSegment: String) async throws {
        let host = try #require(URL(string: "https://example.itslearning.com"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LookupPathProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let directory = SiteDirectory(transport: PublicLookupTransport(host: host, session: session))
        let site = try await directory.site(shortName: shortName)
        #expect(site.title == "https://example.itslearning.com/restapi/sites/shortnames/\(encodedSegment)/v1")
    }

    @Test func blankShortNameIsNotFoundWithoutARead() async {
        let transport = RecordingTransport(routes: [:])
        await #expect(throws: APIError.notFound) { try await SiteDirectory(transport: transport).site(shortName: "  ") }
        #expect(transport.requests.isEmpty)
    }

    @Test func siteOffItslearningIsRefused() async {
        let transport = RecordingTransport(routes: ["sites/shortnames/{name}/v1": Self.entry("other", "https://example.org", id: 4)])
        await #expect(throws: APIError.schema("site base URL is not an itslearning host")) {
            try await SiteDirectory(transport: transport).site(shortName: "other")
        }
    }

    @Test(arguments: [
        ReadResponse(status: 200, contentType: "text/html", body: Data("<html>".utf8)),
        ReadResponse(status: 302, contentType: "application/json", body: Data("{}".utf8)),
        ReadResponse(status: 404, contentType: "application/json", body: Data("{}".utf8)),
    ])
    func anAnswerWithoutASiteIsNotFound(_ response: ReadResponse) async {
        let transport = RecordingTransport(fallback: nil) { _ in response }
        await #expect(throws: APIError.notFound) { try await SiteDirectory(transport: transport).site(shortName: "example") }
        await #expect(throws: APIError.notFound) { try await SiteDirectory(transport: transport).allSites() }
    }

    /// The live lookup answers an unknown short name with 200 and a JSON null.
    @Test func aNullAnswerIsAMissingSite() async {
        let transport = RecordingTransport(fallback: nil) { _ in .json("null", status: 200) }
        await #expect(throws: APIError.notFound) { try await SiteDirectory(transport: transport).site(shortName: "example") }
    }

    /// An outage says nothing about whether the institution exists.
    @Test(arguments: [(500, APIError.server(status: 500)), (503, .server(status: 503)), (429, .throttled(retryAfter: nil))])
    func anOutageIsNotAMissingSite(status: Int, error: APIError) async {
        let transport = RecordingTransport(fallback: nil) { _ in .json("{}", status: status) }
        await #expect(throws: error) { try await SiteDirectory(transport: transport).site(shortName: "example") }
        await #expect(throws: error) { try await SiteDirectory(transport: transport).allSites() }
    }

    @Test func malformedEntryIsASchemaError() async {
        let transport = RecordingTransport(routes: ["sites/all/v1": #"{"EntityArray":[{"Title":"Example"}]}"#])
        await #expect {
            try await SiteDirectory(transport: transport).allSites()
        } throws: { error in
            guard case APIError.schema = error else { return false }
            return true
        }
    }
}

/// Echoes the actual outbound URL in the fixture's title.
private final class LookupPathProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body = #"{"CustomerId":1,"Title":"\#(url.absoluteString)","ShortName":"example","BaseUrl":"https://example.itslearning.com"}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
