import AppKit
import Foundation
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderOutlineTests {
    @Test func redesignedPDFContextMenuUsesOneClockwiseActionPerScope() throws {
        let view = LaerPDFView()
        view.usesRedesignedRotationMenu = true
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        let menu = try #require(view.menu(for: event))
        let titles = menu.items.map(\.title).filter { $0.contains("Rotat") }
        #expect(titles == ["Rotate", "Rotate All", "Reset Rotation"])
    }

    @Test func outlineKeepsDocumentOrderAndUsesInternalDestinations() throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let first = try #require(document.page(at: 0))
        let second = try #require(document.page(at: 1))
        let root = PDFOutline()
        let section = PDFOutline()
        section.label = "Field notes"
        section.destination = PDFDestination(page: first, at: .zero)
        let subsection = PDFOutline()
        subsection.label = "Evening tide"
        subsection.action = PDFActionGoTo(destination: PDFDestination(page: second, at: .zero))
        section.insertChild(subsection, at: 0)
        let external = PDFOutline()
        external.label = "Website"
        external.action = PDFActionURL(url: try #require(URL(string: "https://example.itslearning.com/resource")))
        root.insertChild(section, at: 0)
        root.insertChild(external, at: 1)
        document.outlineRoot = root

        let entries = ReaderOutlineEntry.entries(in: document)
        #expect(entries.map(\.title) == ["Field notes", "Evening tide"])
        #expect(entries.map(\.page) == [0, 1])
        #expect(entries.map(\.depth) == [0, 1])
    }
}

@MainActor
struct ReaderPageChangeTests {
    @Test func aPageTurnPublishesOnceAndNeverRebuildsTheOutline() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try readerFindFixture(pages: 3).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = PDFController(fileId: "outline-cache-\(UUID())")
        await controller.load(url)
        let document = try #require(controller.view.document)
        let root = PDFOutline()
        let chapter = PDFOutline()
        chapter.label = "Field notes"
        chapter.destination = PDFDestination(page: try #require(document.page(at: 1)), at: .zero)
        root.insertChild(chapter, at: 0)
        document.outlineRoot = root

        #expect(controller.outlineEntries.count == 1)
        let builds = controller.outlineBuildCount
        var publishes = 0
        let subscription = controller.objectWillChange.sink { publishes += 1 }
        defer { subscription.cancel() }

        // The same page again publishes nothing.
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: controller.view)
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: controller.view)
        try await Task.sleep(for: .milliseconds(20))
        #expect(publishes == 0)

        controller.go(toPage: 1)
        try await Task.sleep(for: .milliseconds(20))
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: controller.view)
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.pageIndex == 1)
        #expect(publishes == 1)
        #expect(controller.outlineEntries.count == 1)
        #expect(controller.outlineBuildCount == builds)
    }
}
