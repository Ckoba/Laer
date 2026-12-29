import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// What the material reader shows for each kind of item and answer: the page natively, or a way to the
/// institution's website or another one, which it names.
@MainActor
@Suite(.serialized)
struct ReaderRouteSpecTests {
    private static let pageBody = #"""
    {"elementId": 801, "title": "Week page", "contentBlocks": [
      {"contentBlockId": 1, "type": "Text", "title": "Welcome", "order": 1, "processedText": "<p>Bring the field notebook.</p>"}
    ]}
    """#
    private static let emptyBody = #"{"elementId": 801, "title": "Week page", "contentBlocks": null}"#
    private static let unsupportedMediaBody = #"""
    {"elementId": 801, "title": "Week page", "contentBlocks": [
      {"contentBlockId": 1, "type": "Text", "order": 1,
       "processedText": "<p>Watch first.</p><iframe src=\"https://media.example.net/embed/clip\"></iframe>"}
    ]}
    """#
    private static let loginPage = ReadResponse(
        status: 200, contentType: "text/html; charset=utf-8",
        body: Data("<html><form><input type='password'></form></html>".utf8))

    private enum Shows: Equatable {
        case page, emptyPage, website, otherWebsite, noLongerAvailable, nothing, ambiguous
    }

    private static let markers: [(Shows, String)] = [
        (.page, "Bring the field notebook"),
        (.emptyPage, "This page is empty"),
        (.website, "opens on the website"),
        (.otherWebsite, "opens on tool.example.net"),
        (.noLongerAvailable, "no longer available"),
    ]

    private struct Case {
        let name: String
        let resource: Resource
        let page: ReadResponse
        let shows: Shows
    }

    private static func item(_ type: String, url: String? = nil, courseId: Int? = 11) -> Resource {
        Resource(elementId: 801, elementType: type, title: "Sample item", courseId: courseId, url: url)
    }

    private nonisolated static let onSite = "/Note/View_Note.aspx?NoteID=801"
    private nonisolated static let elsewhere = "https://tool.example.net/launch/801"
    private static let activityShell = "/ContentArea/ContentArea.aspx?LocationID=11&LocationType=1&TextURL=%2FCustomActivity%2FCustomActivityOverview.aspx%3FCustomActivityId%3D801"

    private static let cases: [Case] = [
        Case(name: "page", resource: item("Note", url: onSite), page: .json(pageBody), shows: .page),
        Case(name: "page without blocks", resource: item("Note", url: onSite), page: .json(emptyBody), shows: .emptyPage),
        Case(name: "missing page on the site", resource: item("Note", url: onSite), page: .json("{}", status: 404), shows: .website),
        Case(name: "forbidden page on the site", resource: item("Discussion", url: onSite), page: .json("{}", status: 403), shows: .website),
        Case(name: "not JSON on the site", resource: item("WebLink", url: onSite),
             page: ReadResponse(status: 200, contentType: "text/plain", body: Data("x".utf8)), shows: .website),
        Case(name: "missing page elsewhere", resource: item("WebLink", url: elsewhere), page: .json("{}", status: 404), shows: .otherWebsite),
        Case(name: "login page on the site", resource: item("Note", url: onSite), page: loginPage, shows: .nothing),
        Case(name: "missing page with no link", resource: item("SomethingNew"), page: .json("{}", status: 404), shows: .noLongerAvailable),
        Case(name: "activity in its course", resource: item("CustomActivity", url: activityShell), page: .json("{}", status: 404), shows: .website),
        Case(name: "activity with no link", resource: item("CustomActivity"), page: .json("{}", status: 404), shows: .website),
        Case(name: "activity outside a course", resource: item("CustomActivity", courseId: nil), page: .json("{}", status: 404), shows: .website),
        Case(name: "activity elsewhere", resource: item("CustomActivity", url: elsewhere), page: .json("{}", status: 404), shows: .website),
        Case(name: "activity with a page", resource: item("CustomActivity", url: activityShell), page: .json(pageBody), shows: .page),
    ]

    @Test func eachItemAndAnswerHasOneDestination() async throws {
        for entry in Self.cases {
            let labels = try await reader(entry.resource, page: entry.page, expectsSessionEnd: entry.shows == .nothing) { labels in
                Self.shows(labels) != .nothing || entry.shows == .nothing
            }
            #expect(Self.shows(labels) == entry.shows, "\(entry.name): \(labels)")
            #expect(labels.contains { $0.contains("Sample item") || $0.contains("Week page") }, "\(entry.name): \(labels)")
        }
    }

    /// Media Laer can't play offers the website, on the institution's site and elsewhere.
    @Test(arguments: [("Note", onSite), ("WebLink", elsewhere)])
    func unplayableMediaOffersTheWebsite(type: String, url: String) async throws {
        let labels = try await reader(Self.item(type, url: url), page: .json(Self.unsupportedMediaBody)) {
            $0.contains { $0.contains("type of embedded media") }
        }
        // The header keeps its own "Open on the website" icon; what the note offers follows its line.
        #expect(Self.note(labels).contains { $0.contains("Open on the website") }, "\(labels)")
    }

    /// The student deletes the file in Finder and comes back to the page.
    @Test func aPagesFileIsMarkedSavedOnlyWhileItsBytesAreThere() async throws {
        let body = #"""
            {"elementId": 801, "title": "Week page", "contentBlocks": [{"contentBlockId": 1, "type": "File", "order": 1, "files": [
              {"name": "Tide table.pdf", "url": "https://example.itslearning.com/file/11?document=first-fixture"}
            ]}]}
            """#
        let transport = RecordingTransport(fallback: FixtureWorld()) { $0.routeTemplate == "pages/{id}/v1" ? .json(body) : nil }
        try await withTestModel(transport: transport) { model in
            let page = try JSONDecoder().decode(PageContent.self, from: Data(body.utf8))
            let file = try #require(page.orderedBlocks.first?.files?.first)
            await model.files.openContentFile(file, blockId: 1)
            let saved = try #require(model.files.localFileURL(for: AccountFiles.contentFileKey(file, blockId: 1)))
            model.reader.close()
            for isThere in [true, false] {
                if !isThere { try FileManager.default.removeItem(at: saved) }
                let labels = try await render(Self.item("Note", url: Self.onSite), model: model, transport: transport) {
                    $0.contains { $0.contains("Tide table") }
                }
                #expect(labels.contains { $0.contains("Tide table") }, "\(labels)")
                #expect(labels.contains { $0.contains("Saved") } == isThere, "\(labels)")
            }
        }
    }

    /// The media note's line and what follows it, in reading order.
    private static func note(_ labels: [String]) -> [String] {
        Array(labels.drop { !$0.contains("type of embedded media") })
    }

    private static func shows(_ labels: [String]) -> Shows {
        let found = markers.filter { _, marker in labels.contains { $0.localizedCaseInsensitiveContains(marker) } }
        guard let first = found.first else { return .nothing }
        return found.count == 1 ? first.0 : .ambiguous
    }

    // MARK: - Hosting

    private func reader(
        _ resource: Resource, page: ReadResponse, expectsSessionEnd: Bool = false,
        settled: ([String]) -> Bool
    ) async throws -> [String] {
        let transport = RecordingTransport(fallback: FixtureWorld()) { request in
            guard request.routeTemplate == "pages/{id}/v1" else { return nil }
            return page
        }
        return try await withTestModel(transport: transport) { model in
            let labels = try await render(resource, model: model, transport: transport) { labels in
                (!expectsSessionEnd || model.sessionNotice != nil) && settled(labels)
            }
            if expectsSessionEnd { try #require(model.sessionNotice != nil) }
            return labels
        }
    }

    private func render(
        _ resource: Resource, model: AppModel, transport: RecordingTransport, settled: ([String]) -> Bool
    ) async throws -> [String] {
        let host = NSHostingView(rootView: PageReaderView(resource: resource) {}
            .environment(model)
            .environment(model.navigation)
            .transaction { $0.disablesAnimations = true })
        let window = unshownWindow(host, 900, 700, .borderless, deferred: true)
        defer { window.contentView = nil }
        var labels: [String] = []
        for step in 0..<40 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            host.layoutSubtreeIfNeeded()
            let read = transport.requests.contains { $0.routeTemplate == "pages/{id}/v1" }
            guard read else { continue }
            labels = AccessibilityTree.texts(in: host)
            if settled(labels), step > 4 { break }
        }
        return labels
    }
}
