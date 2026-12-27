import AppKit
import Foundation
import LaerCore
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderCitationTests {
    private static let reading = Resource(elementId: 31, elementType: "LearningToolElement",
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
        let window = NSWindow(contentRect: bounds, styleMask: [], backing: .buffered, defer: true)
        window.contentView = controller.view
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
            let downloads = try #require(model.downloads)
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
            let slides = try #require(model.viewerItem)
            #expect(slides.planReadings.map(\.elementId) == [90032])
            let outside = try #require(ReaderCitation.links(in: "Lind (2021, p. 2)", among: [Self.reading]).first)
            #expect(!(await model.openCitedReading(outside, from: slides)))
            #expect(model.pairedReadingID == nil)
            let missingPage = try #require(ReaderCitation.links(in: "Lind (2021, p. 80)", among: slides.planReadings).first)
            #expect(!(await model.openCitedReading(missingPage, from: slides)))
            #expect(model.pairedReadingID == nil)
            let link = try #require(ReaderCitation.links(in: "Lind (2021, p. 2)", among: slides.planReadings).first)
            #expect(await model.openCitedReading(link, from: slides))
            #expect(model.viewerItem == slides)
            let reading = try #require(model.viewerTabs.first(where: { $0.id == model.pairedReadingID }))
            #expect(reading.id == link.reading.id)
            #expect(reading.startPage == 1)
            model.closeTab(reading)
            #expect(model.pairedReadingID == nil)
            #expect(model.viewerItem == slides)
        }
    }

    @Test func stacksTheReadingAtHalfScreenAndUsesColumnsWhenWide() throws {
        let half = ReaderPairLayout(size: CGSize(width: 650, height: 760), paired: true)
        let wide = ReaderPairLayout(size: CGSize(width: 1000, height: 760), paired: true)
        #expect(try #require(half.reading).minY == half.slides.maxY)
        #expect(try #require(wide.reading).minX == wide.slides.maxX)
    }

}
