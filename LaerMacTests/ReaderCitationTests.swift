import AppKit
import Foundation
import LaerCore
import LaerFixtures
import PDFKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct ReaderCitationTests {
    static let reading = Resource(elementId: 31, elementType: "LearningToolElement",
                                          title: "Lind, 2021 — Salt Marsh Tides.pdf", courseId: 4)
    private static let other = Resource(elementId: 32, elementType: "LearningToolElement",
                                        title: "Lind, 2021 — Estuary Sediment.pdf", courseId: 4)

    @Test func matchesAnExplicitPageAndUniqueAuthorAndYear() throws {
        let text = "Background. Lind (2021, p. 8) and (Lind, 2021, p. 12)."
        let matches = ReaderCitation.links(in: text, among: [Self.reading])
        #expect(matches.map(\.label) == ["Lind (2021, p. 8)", "(Lind, 2021, p. 12)"])
        #expect(matches.map(\.page) == [8, 12])
        #expect(matches.allSatisfy { $0.reading.id == Self.reading.id })
        let range = try #require(matches.first?.range)
        #expect((text as NSString).substring(with: range) == "Lind (2021, p. 8)")
    }

    @Test func aQuotedTitleDisambiguatesButAConflictingTitleLeavesPlainText() throws {
        #expect(ReaderCitation.links(in: "Lind (2021, p. 8)", among: [Self.reading, Self.other]).isEmpty)
        let result = try #require(ReaderCitation.links(in: "Lind (2021, p. 8), “Salt Marsh Tides”",
                                                      among: [Self.reading, Self.other]).first)
        #expect(result.reading.id == Self.reading.id)
        #expect(ReaderCitation.links(in: "Lind (2021, p. 8) “Tidal Flows”", among: [Self.reading]).isEmpty)
    }

    @Test func requiresAnExactAuthorYearAndPositivePageAmongAttachedPDFs() {
        let text = "Lind (2021, p. 8)"
        #expect(ReaderCitation.links(in: text, among: []).isEmpty)
        for title in ["Linden 2021.pdf", "Lind 2022.pdf", "Lind 2021.pptx", "Lind Salt Marsh Tides.pdf"] {
            var file = Self.reading
            file.title = title
            #expect(ReaderCitation.links(in: text, among: [file]).isEmpty)
        }
        for reference in ["Lind (2021)", "Lind (2021, p. 0)", "Lind (2021, pp. 8–9)", "Doe and Lind (2021, p. 8)"] {
            #expect(ReaderCitation.links(in: reference, among: [Self.reading]).isEmpty)
        }
    }

    @Test func resolvesAnExactPageLabelOrAnOrdinaryPageNumber() throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 3)))
        #expect(ReaderCitation.pageIndex(for: 2, in: document) == 1)
        #expect(ReaderCitation.pageIndex(for: 7, in: document) == nil)
    }

    /// An excerpt keeps its printed page numbers. A number it does not hold, or holds twice, opens no page rather than
    /// the wrong one.
    @Test func aNumberedExcerptOpensAtItsPrintedPage() throws {
        let pages = ["One", "Two", "Three"]
        let excerpt = try #require(PDFDocument(data: ReaderQuoteTests.labelledPDF("0 << /S /D /St 45 >>", pages: pages)))
        try #require((0..<3).map { excerpt.page(at: $0)?.label } == ["45", "46", "47"])
        #expect(ReaderCitation.pageIndex(for: 46, in: excerpt) == 1)
        #expect(ReaderCitation.pageIndex(for: 2, in: excerpt) == nil)

        let repeated = try #require(PDFDocument(data: ReaderQuoteTests.labelledPDF("0 << /S /D >> 2 << /S /D /St 2 >>", pages: pages)))
        try #require((0..<3).map { repeated.page(at: $0)?.label } == ["1", "2", "2"])
        #expect(ReaderCitation.pageIndex(for: 1, in: repeated) == 0)
        #expect(ReaderCitation.pageIndex(for: 2, in: repeated) == nil)
    }

    @Test func attachesAnActionOnlyToTheMatchedCitationInTheRenderedSlide() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try readerFindFixture(pages: 1, landscape: true,
                              slideCitations: ["Lind (2021, p. 2)", "Dahl (2017, p. 3)"]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = PDFController(fileId: UUID().uuidString)
        let bounds = CGRect(x: 0, y: 0, width: 680, height: 480)
        let window = unshownWindow(controller.view, bounds.width, bounds.height, [], deferred: true)
        defer { window.contentView = nil }
        await controller.load(url)
        controller.go(toPage: 0)
        controller.view.layoutSubtreeIfNeeded()

        var opened: ReaderCitation?
        controller.citationLinks.configure(readings: [Self.reading], isSlideDeck: false) { opened = $0 }
        let page = try #require(controller.view.document?.page(at: 0))
        let links = page.annotations.filter { $0.type == "Link" }
        #expect(links.map(\.contents) == ["Lind (2021, p. 2)"])
        let link = try #require(links.first?.url)
        controller.citationLinks.pdfViewWillClick(onLink: controller.view, with: link)
        #expect(opened?.reading == Self.reading)
        #expect(opened?.page == 2)

        controller.citationLinks.remove()
        #expect(page.annotations.isEmpty)
    }

    /// PDFKit adds the text of a scan some time after the page is shown.
    @Test func aPageThatGetsItsTextLaterStillGetsItsLinks() throws {
        let source = try #require(PDFDocument(data: readerFindFixture(pages: 1, landscape: true, slideCitations: ["Lind (2021, p. 2)"])))
        source.delegate = LateTextPages.shared
        let page = try #require(source.page(at: 0) as? LateTextPage)
        let view = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 680, height: 480))
        view.document = source
        defer { view.tearDown() }
        let citations = ReaderCitationLinks(view: view)
        citations.configure(readings: [Self.reading], isSlideDeck: true) { _ in }
        #expect(!citations.hasLinks)

        // A page without text costs no reading of its text as the reader scrolls.
        let asked = page.textReads
        for _ in 0..<50 { NotificationCenter.default.post(name: .PDFViewVisiblePagesChanged, object: view) }
        #expect(page.textReads == asked)

        page.hasText = true
        NotificationCenter.default.post(name: .PDFViewVisiblePagesChanged, object: view)
        #expect(page.annotations.filter { $0.type == "Link" }.map(\.contents) == ["Lind (2021, p. 2)"])
        let once = page.textReads
        NotificationCenter.default.post(name: .PDFViewVisiblePagesChanged, object: view)
        #expect(page.textReads == once)
        citations.remove()
    }

    private func lateTextSlide() throws -> (PDFDocument, LateTextPage) {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 1, landscape: true, slideCitations: ["Lind (2021, p. 2)"])))
        document.delegate = LateTextPages.shared
        return (document, try #require(document.page(at: 0) as? LateTextPage))
    }

    /// Adds the page's text as PDFKit does, off the main thread, and lets the main thread hear of it.
    private func addText(to page: LateTextPage) async {
        nonisolated(unsafe) let page = page
        await Task.detached { ReaderPDFScanText.adding(to: page) { page.hasText = true } }.value
        await withCheckedContinuation { heard in DispatchQueue.main.async { heard.resume() } }
    }

    /// A student who stays on a one-page scan gives the reader no other sign that the text is there.
    @Test func aPageGetsItsLinksAsSoonAsItsTextIsAdded() async throws {
        let (document, page) = try lateTextSlide()
        let view = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 680, height: 480))
        view.document = document
        defer { view.tearDown() }
        let citations = ReaderCitationLinks(view: view)
        citations.configure(readings: [Self.reading], isSlideDeck: true) { _ in }
        #expect(!citations.hasLinks)
        await addText(to: page)
        #expect(page.annotations.filter { $0.type == "Link" }.map(\.contents) == ["Lind (2021, p. 2)"])
        citations.remove()
        #expect(page.annotations.isEmpty)
    }

    /// PDFKit can finish a page after its document was closed or another took its place.
    @Test func textThatComesAfterTheDocumentIsGoneChangesNothing() async throws {
        let (document, page) = try lateTextSlide()
        let (next, nextPage) = try lateTextSlide()
        let view = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 680, height: 480))
        view.document = document
        defer { view.tearDown() }
        let citations = ReaderCitationLinks(view: view)
        citations.configure(readings: [Self.reading], isSlideDeck: true) { _ in }
        view.document = next
        await addText(to: page)
        #expect(!citations.hasLinks && page.annotations.isEmpty)
        citations.configure(readings: [Self.reading], isSlideDeck: true) { _ in }
        await addText(to: page)
        #expect(!citations.hasLinks && page.annotations.isEmpty && nextPage.annotations.isEmpty)
        citations.remove()
        await addText(to: nextPage)
        #expect(!citations.hasLinks && nextPage.annotations.isEmpty)
    }

    /// The news that a page has its text does not keep a closed page alive until it is heard.
    @Test func theNewsOfAddedTextHoldsNoPage() throws {
        weak var released: PDFPage?
        try autoreleasepool {
            let (_, page) = try lateTextSlide()
            ReaderPDFScanText.adding(to: page) { page.hasText = true }
            released = page
        }
        #expect(released == nil)
    }

    @Test func opensOnlyAReadingAttachedToTheSlidesPlanAndKeepsTheSlidesCurrent() async throws {
        try await withTestModel { model in
            let plan = try JSONDecoder().decode(PlanPreview.self, from: Data("""
            {"id": 812, "title": "Field methods", "courseId": 4, "elements": [
                {"id": 90031, "title": "Survey slides.pdf", "isResource": true},
                {"id": 90032, "title": "Lind, 2021 — Salt Marsh Tides.pdf", "isResource": true}
            ]}
            """.utf8))
            let elements = try #require(plan.elements)
            let slidesElement = try #require(elements.first)
            let downloads = try #require(model.account?.files.store)
            try FileManager.default.createDirectory(at: model.localDataRoot, withIntermediateDirectories: true)
            for element in elements {
                let resource = model.navigation.resource(for: element, courseId: 4)
                let stage = model.localDataRoot.appending(component: UUID().uuidString)
                try readerFindFixture(pages: 3).write(to: stage)
                _ = try await downloads.commit(stagedFile: stage, resourceKey: resource.id, suggestedName: resource.title,
                                               contentType: "application/pdf", at: .now)
            }

            let opening = try #require(model.navigation.openPlanElement(slidesElement, courseId: 4, plan: plan))
            await opening.value
            let slides = try #require(model.reader.item)
            #expect(slides.planReadings.map(\.elementId) == [90032])
            // The same slides from Home, Search or Resources, which know no plan.
            _ = await model.open(model.navigation.resource(for: slidesElement, courseId: 4))
            #expect(model.reader.item?.planReadings.map(\.elementId) == [90032])
            let outside = try #require(ReaderCitation.links(in: "Lind (2021, p. 2)", among: [Self.reading]).first)
            #expect(!(await model.openCitedReading(outside, from: slides)))
            #expect(model.reader.pairedReadingID == nil)
            let missingPage = try #require(ReaderCitation.links(in: "Lind (2021, p. 80)", among: slides.planReadings).first)
            #expect(!(await model.openCitedReading(missingPage, from: slides)))
            #expect(model.reader.pairedReadingID == nil)
            let link = try #require(ReaderCitation.links(in: "Lind (2021, p. 2)", among: slides.planReadings).first)
            #expect(await model.openCitedReading(link, from: slides))
            #expect(model.reader.item == slides)
            let reading = try #require(model.reader.tabs.first(where: { $0.id == model.reader.pairedReadingID }))
            #expect(reading.id == link.reading.id)
            #expect(reading.startPage == 1)
            model.reader.closeTab(reading)
            #expect(model.reader.pairedReadingID == nil)
            #expect(model.reader.item == slides)
        }
    }

    /// Tabs brought back at launch know their file and course, not the plan they were opened from.
    /// Slides downloaded for the first time have no file yet when their tab opens.
    @Test(arguments: [false, true]) func slidesOpenedWithoutTheirPlanFindItsReadings(downloads: Bool) async throws {
        let plan = #"""
            {"id": 812, "title": "Field methods", "courseId": 0, "orderNumber": 1, "elements": [
                {"id": 90031, "title": "Survey slides.pdf", "isResource": true},
                {"id": 90032, "title": "Lind, 2021 — Salt Marsh Tides.pdf", "isResource": true}]}
            """#
        let transport = specTransport { request in
            request.routeTemplate == "course/{id}/plans/all/v1" ? .json(FixtureResponses.plansPage([plan])) : nil
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let course = try #require(model.courses.all.first?.courseId)
            await model.content.loadPlans(courseId: course)
            let element = try #require(model.content.plans[course]?.first?.elements?.first)
            let slides = model.navigation.resource(for: element, courseId: course)
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture(pages: 1).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var tab = ViewerItem(id: slides.id, title: slides.title, fileURL: downloads ? nil : url, courseId: course)
            if downloads { model.reader.item = tab } else { model.reader.showRestored([tab], front: 0) }
            let host = NSHostingView(rootView: FileViewerHost().environment(model).environment(model.navigation))
            let window = unshownWindow(host, 600, 500, .borderless)
            defer { window.contentView = nil }
            if downloads {
                await waitUntil { host.layoutSubtreeIfNeeded(); return AccessibilityTree.texts(in: host).contains("Downloading file…") }
                try #require(AccessibilityTree.texts(in: host).contains("Downloading file…"))
                tab.fileURL = url
                model.reader.updateTab(tab)
            }
            await waitUntil { host.layoutSubtreeIfNeeded(); return model.reader.item?.planReadings.isEmpty == false }
            #expect(model.reader.item?.planReadings.map(\.elementId) == [90032])
        }
    }

    @Test func stacksTheReadingAtHalfScreenAndUsesColumnsWhenWide() throws {
        let half = ReaderPairLayout(size: CGSize(width: 650, height: 760), paired: true)
        let wide = ReaderPairLayout(size: CGSize(width: 1000, height: 760), paired: true)
        #expect(try #require(half.reading).minY == half.slides.maxY)
        #expect(try #require(wide.reading).minX == wide.slides.maxX)
    }

}

/// A page whose text is not there yet.
private final class LateTextPage: PDFPage {
    // PDFKit makes pages without running Swift's initialisers, so these start as zero.
    nonisolated(unsafe) var hasText: Bool
    nonisolated(unsafe) var textReads: Int
    override init() { hasText = false; textReads = 0; super.init() }
    override var numberOfCharacters: Int { hasText ? super.numberOfCharacters : 0 }
    override var string: String? {
        textReads += 1
        return hasText ? super.string : nil
    }
}

private final class LateTextPages: NSObject, PDFDocumentDelegate, Sendable {
    static let shared = LateTextPages()
    func classForPage() -> AnyClass { LateTextPage.self }
}
