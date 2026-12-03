import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// The debug probes may only keep structure, never values from the account.
@Suite struct ProbeSafetyTests {
    @Test func shapeReportKeepsStructureAndDropsValues() throws {
        let json = #"{"Name":"Private Person","Id":42,"ElementType":"Folder","When":"2030-01-02T03:04:05Z","Link":"https://example.itslearning.com/secret","Items":[{"A":"hidden"},{"B":true}]}"#
        let report = try #require(ShapeReport.describe(json: Data(json.utf8)))
        #expect(!report.contains("Private"))
        #expect(!report.contains("42"))
        #expect(!report.contains("secret"))
        #expect(!report.contains("hidden"))
        #expect(report.contains("enum:Folder"))
        #expect(report.contains("When: date"))
        #expect(report.contains("Link: absolute-url"))
    }

    @Test func activityShapesRecordOnlyTemplatesStatusesAndShape() async throws {
        let route = "element/embedded/{id}/content/v1"
        let transport = RecordingTransport(routes: [route: #"{"ElementType":"Synthetic value","Body":"Example activity text"}"#])
        let shapes = try await RouteProbe.activityShapes(elementId: 42, transport: transport)
        let shape = try #require(shapes[route])
        #expect(transport.requests.contains { $0.routeTemplate == route && $0.path == "/restapi/personal/element/embedded/42/content/v1" })
        #expect(shape.contains("status 200"))
        #expect(shape.contains("ElementType: text"))
        #expect(!shape.contains("Synthetic value"))
        #expect(!shape.contains("Example activity text"))
    }
}
