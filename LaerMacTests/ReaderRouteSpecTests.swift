import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
import Vision
@testable import Laer

/// What the material reader shows for each kind of item and answer: the page natively, the
/// institution's page in the Site view, or a way to the website. The fixture app has no website
/// session, so the Site view shows its own "couldn't load" line here.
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
        case page, emptyPage, siteView, websiteOnly, noLongerAvailable, nothing
    }

    private static let markers: [(Shows, String)] = [
        (.page, "Bring the field notebook"),
        (.emptyPage, "This page is empty"),
        (.siteView, "website view"),
        (.websiteOnly, "needs an external website"),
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

    private static let onSite = "/Note/View_Note.aspx?NoteID=801"
    private static let elsewhere = "https://tool.example.net/launch/801"
    private static let activityShell = "/ContentArea/ContentArea.aspx?LocationID=11&LocationType=1&TextURL=%2FCustomActivity%2FCustomActivityOverview.aspx%3FCustomActivityId%3D801"

    private static let cases: [Case] = [
        Case(name: "page", resource: item("Note", url: onSite), page: .json(pageBody), shows: .page),
        Case(name: "page without blocks", resource: item("Note", url: onSite), page: .json(emptyBody), shows: .emptyPage),
        Case(name: "missing page on the site", resource: item("Note", url: onSite), page: .json("{}", status: 404), shows: .siteView),
        Case(name: "forbidden page on the site", resource: item("Discussion", url: onSite), page: .json("{}", status: 403), shows: .siteView),
        Case(name: "not JSON on the site", resource: item("WebLink", url: onSite),
             page: ReadResponse(status: 200, contentType: "text/plain", body: Data("x".utf8)), shows: .siteView),
        Case(name: "missing page elsewhere", resource: item("WebLink", url: elsewhere), page: .json("{}", status: 404), shows: .websiteOnly),
        Case(name: "login page on the site", resource: item("Note", url: onSite), page: loginPage, shows: .nothing),
        Case(name: "missing page with no link", resource: item("SomethingNew"), page: .json("{}", status: 404), shows: .noLongerAvailable),
        Case(name: "activity in its course", resource: item("CustomActivity", url: activityShell), page: .json("{}", status: 404), shows: .siteView),
        Case(name: "activity with no link", resource: item("CustomActivity"), page: .json("{}", status: 404), shows: .siteView),
        Case(name: "activity outside a course", resource: item("CustomActivity", courseId: nil), page: .json("{}", status: 404), shows: .siteView),
        Case(name: "activity elsewhere", resource: item("CustomActivity", url: elsewhere), page: .json("{}", status: 404), shows: .siteView),
        Case(name: "activity with a page", resource: item("CustomActivity", url: activityShell), page: .json(pageBody), shows: .page),
    ]

    @Test func eachItemAndAnswerHasOneDestination() async throws {
        for entry in Self.cases {
            let labels = try await reader(entry.resource, page: entry.page) { labels in
                Self.shows(labels) != .nothing || entry.shows == .nothing
            }
            #expect(Self.shows(labels) == entry.shows, "\(entry.name): \(labels)")
            #expect(labels.contains { $0.contains("Sample item") || $0.contains("Week page") }, "\(entry.name): \(labels)")
        }
    }

    /// Media Laer can't play offers the Site view when the item has one, and the website otherwise.
    @Test func unplayableMediaOffersTheSiteViewOrTheWebsite() async throws {
        let onSite = try await reader(Self.item("Note", url: Self.onSite), page: .json(Self.unsupportedMediaBody)) {
            $0.contains { $0.contains("type of embedded media") }
        }
        #expect(onSite.contains { $0.contains("Open the site view in Laer") }, "\(onSite)")
        #expect(!onSite.contains { $0.contains("Open on the website") }, "\(onSite)")

        let elsewhere = try await reader(Self.item("WebLink", url: Self.elsewhere), page: .json(Self.unsupportedMediaBody)) {
            $0.contains { $0.contains("type of embedded media") }
        }
        #expect(elsewhere.contains { $0.contains("Open on the website") }, "\(elsewhere)")
        #expect(!elsewhere.contains { $0.contains("site view in Laer") }, "\(elsewhere)")
    }

    private static func shows(_ labels: [String]) -> Shows {
        let found = markers.filter { _, marker in labels.contains { $0.localizedCaseInsensitiveContains(marker) } }
        return found.count == 1 ? found[0].0 : .nothing
    }

    // MARK: - Hosting

    private func reader(
        _ resource: Resource, page: ReadResponse, settled: ([String]) -> Bool
    ) async throws -> [String] {
        let transport = RecordingTransport(fallback: FixtureWorld()) { request in
            guard request.routeTemplate == "pages/{id}/v1" else { return nil }
            return page
        }
        let model = await AppModel.forTesting(transport: transport)
        do {
            let labels = try await render(resource, model: model, transport: transport, settled: settled)
            await model.cleanupForTesting()
            return labels
        } catch {
            await model.cleanupForTesting()
            throw error
        }
    }

    private func render(
        _ resource: Resource, model: AppModel, transport: RecordingTransport, settled: ([String]) -> Bool
    ) async throws -> [String] {
        let host = NSHostingView(rootView: PageReaderView(resource: resource) {}
            .environment(model)
            .environment(model.navigation)
            .transaction { $0.disablesAnimations = true })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        var labels: [String] = []
        for step in 0..<40 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            host.layoutSubtreeIfNeeded()
            let read = transport.requests.contains { $0.routeTemplate == "pages/{id}/v1" }
            guard read else { continue }
            labels = try recognizedText(host)
            if settled(labels), step > 4 { break }
        }
        return labels
    }

    /// Hidden hosting windows have no accessibility tree, so the render is read back locally.
    private func recognizedText(_ host: NSView) throws -> [String] {
        let size = host.bounds.size
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}
