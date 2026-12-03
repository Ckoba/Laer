import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// What an activity's overview read gives the reader for each kind of answer.
@MainActor
@Suite(.serialized)
struct ActivityReadSpecTests {
    /// Each overview answer either gives the reader the description, or leaves it to fall back.
    @Test func eachOverviewAnswerIsAcceptedOrRefused() throws {
        let requests = ActivityRoutes.overviewRequests(for: ActivityAnswers.activity, site: ActivityAnswers.site)
        try #require(requests.count == 2)
        for answer in ActivityAnswers.all {
            for request in requests {
                let response = answer.response(request)
                let accepted = ActivityRoutes.acceptsHTML(response, for: request, site: ActivityAnswers.site)
                let shown = accepted ? ActivityContent.body(in: response.body) : nil
                #expect(shown?.trimmingCharacters(in: .whitespacesAndNewlines) == answer.shows,
                        "\(answer.name) for \(request.routeTemplate)")
            }
        }
    }

    /// A fixture account that doesn't answer the overview gets no native activity.
    @Test func unansweredOverviewGivesNoActivity() async throws {
        let model = await AppModel.forTesting(transport: RecordingTransport(fallback: FixtureWorld()) { _ in nil })
        let read = await ActivityRead.load(ActivityAnswers.activity, using: model)
        #expect(read == nil)
        await model.cleanupForTesting()
    }
}

/// The activity read through the `ReadTransport` seam, fed by fixtures.
@MainActor
@Suite(.serialized)
struct ActivityReadTransportSpecTests {
    /// Answers both overview routes with `answer`, and records what was asked.
    private func overview(_ answer: ActivityAnswers.Answer) -> RecordingTransport {
        RecordingTransport(fallback: FixtureWorld()) { request in
            request.accept == .page ? answer.response(request) : nil
        }
    }

    @Test func readsTheDescriptionOrRefusesEachAnswer() async throws {
        for answer in ActivityAnswers.all {
            let transport = overview(answer)
            let read = try await ActivityRead.read(
                ActivityAnswers.activity, site: ActivityAnswers.site, through: transport, isCurrent: { true })
            #expect(read?.html.trimmingCharacters(in: .whitespacesAndNewlines) == answer.shows, "\(answer.name)")
            let asked = transport.requests.map(\.routeTemplate)
            if answer.shows == nil {
                // A refused inner page falls back to the course shell before the reader gives up.
                #expect(asked == [
                    "CustomActivity/CustomActivityOverview.aspx?CustomActivityId={id}",
                    "ContentArea/ContentArea.aspx?LocationID={id}&LocationType&TextURL",
                ], "\(answer.name)")
            } else {
                #expect(asked == ["CustomActivity/CustomActivityOverview.aspx?CustomActivityId={id}"])
                #expect(read?.url.path == "/CustomActivity/CustomActivityOverview.aspx")
            }
            #expect(transport.requests.allSatisfy { $0.accept == .page })
        }
    }

    @Test func aFailedReadTriesTheShellThenGivesNothing() async throws {
        struct Offline: Error {}
        let transport = RecordingTransport(fallback: nil) { _ in throw Offline() }
        let read = try await ActivityRead.read(
            ActivityAnswers.activity, site: ActivityAnswers.site, through: transport, isCurrent: { true })
        #expect(read == nil)
        #expect(transport.requests.count == 2)
    }

    @Test func aChangedAccountStopsTheRead() async throws {
        let complete = try #require(ActivityAnswers.all.first { $0.shows != nil })
        let transport = overview(complete)
        let read = try await ActivityRead.read(
            ActivityAnswers.activity, site: ActivityAnswers.site, through: transport, isCurrent: { false })
        #expect(read == nil)
        #expect(transport.requests.isEmpty)
    }

    /// The model hands the read its page transport, and the description reaches the reader.
    @Test func theModelReadsTheOverviewThroughItsTransport() async throws {
        let complete = try #require(ActivityAnswers.all.first { $0.shows != nil })
        let transport = overview(complete)
        let model = await AppModel.forTesting(transport: transport)
        let read = await ActivityRead.load(ActivityAnswers.activity, using: model)
        #expect(read?.html.contains("Read chapter two.") == true)
        #expect(transport.requests.contains { $0.accept == .page })
        await model.cleanupForTesting()
    }
}

/// Synthetic overview answers. Every value is invented.
nonisolated enum ActivityAnswers {
    static let site = FixtureResponses.site.baseURL
    static let activity = Resource(elementId: 42, elementType: "CustomActivity", title: "Sample task", courseId: 11)
    static let description = "<div class='activity-description'><p>Read chapter two.</p></div>"

    struct Answer: Sendable {
        let name: String
        let response: @Sendable (ReadRequest) -> ReadResponse
        /// The description the reader shows, or nil when the reader must fall back.
        let shows: String?
    }

    static func html(_ body: String, at request: ReadRequest, status: Int = 200, type: String = "text/html; charset=utf-8") -> ReadResponse {
        ReadResponse(status: status, contentType: type, finalURL: URL(string: request.relativeURLString, relativeTo: site)?.absoluteURL,
                     body: Data(body.utf8))
    }

    static let all: [Answer] = [
        Answer(name: "complete", response: { html("<html><body>\(description)</body></html>", at: $0) }, shows: "<p>Read chapter two.</p>"),
        Answer(name: "empty", response: { html("", at: $0) }, shows: nil),
        Answer(name: "no description", response: { html("<html><body><nav>Menu</nav></body></html>", at: $0) }, shows: nil),
        Answer(name: "login page as 200", response: { request in
            var response = html("<html><body>\(description)</body></html>", at: request)
            response.finalURL = URL(string: "/Index.aspx?ReturnUrl=%2Flogin", relativeTo: site)?.absoluteURL
            return response
        }, shows: nil),
        Answer(name: "password form at the same address", response: {
            html("<html><body><form><input type='password'></form>\(description)</body></html>", at: $0)
        }, shows: nil),
        Answer(name: "not HTML", response: { html(#"{"Description": "x"}"#, at: $0, type: "application/json") }, shows: nil),
        Answer(name: "forbidden", response: { html("<html><body>\(description)</body></html>", at: $0, status: 403) }, shows: nil),
        Answer(name: "server error", response: { html("<html><body>\(description)</body></html>", at: $0, status: 500) }, shows: nil),
        Answer(name: "other origin", response: { request in
            var response = html("<html><body>\(description)</body></html>", at: request)
            response.finalURL = URL(string: "https://elsewhere.example.net\(request.relativeURLString)")
            return response
        }, shows: nil),
    ]
}
