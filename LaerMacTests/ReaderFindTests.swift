import AppKit
import Dispatch
import PDFKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct ReaderFindTests {
    @Test func nativePageFindHighlightsInReadingOrderAndWraps() throws {
        let first = NSTextView(usingTextLayoutManager: false)
        first.string = "🌊 Tide and tide"
        let second = NSTextView(usingTextLayoutManager: false)
        second.string = "The evening tide"
        let find = PageTextFind()
        find.updateSection(second, order: [1])
        find.updateSection(first, order: [0])
        find.open()
        find.search("tide")

        let tokens = NewUITokens(scheme: .light)
        func ink(in view: NSTextView, at index: Int) -> NSColor? {
            view.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        }
        #expect(find.countText == "1 of 3")
        #expect(ink(in: first, at: 3) == NSColor(tokens.findCurrentMatch))
        #expect(ink(in: second, at: 12) == NSColor(tokens.findMatch))
        find.step(.previous)
        #expect(find.countText == "3 of 3")
        #expect(ink(in: first, at: 3) == NSColor(tokens.findMatch))
        #expect(ink(in: second, at: 12) == NSColor(tokens.findCurrentMatch))
        find.step(.next)
        #expect(find.countText == "1 of 3")
        find.close()
        #expect(ink(in: first, at: 3) == nil)
        #expect(ink(in: second, at: 12) == nil)
    }

    @Test func searchesPDFAndWrapsInBothDirections() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        try await finish(find)

        #expect(find.matches.compactMap(\.string) == ["Tide", "tide", "tide"])
        #expect(find.countText == "1 of 3")
        find.step(.previous)
        #expect(find.countText == "3 of 3")
        let selection = try #require(find.currentMatch)
        #expect(selection.pages.first === document.page(at: 1))
        find.step(.next)
        #expect(find.countText == "1 of 3")
        find.step(.next)
        #expect(find.countText == "2 of 3")
    }

    /// The fixture has "tide" on each of its pages.
    @Test func findStartsFromThePageOnScreen() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 6)))
        func page(_ find: ReaderFind) throws -> Int {
            document.index(for: try #require(find.currentMatch?.pages.first))
        }
        let find = ReaderFind()
        find.open(in: document, from: 3)
        find.search("ti", in: document, from: 3)
        try await finish(find)
        #expect(try page(find) == 3)
        find.step(.previous)
        #expect(try page(find) == 2)
        // More typing goes on from the match shown.
        find.search("tide", in: document, from: 2)
        try await finish(find)
        #expect(try page(find) == 2)

        // Nothing further on: the search goes round to the top.
        find.search("Page 1:", in: document, from: 5)
        try await finish(find)
        #expect(try page(find) == 0)
    }

    @Test func manyPDFMatchesReachTheHighlightsInFewBatches() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 40)))
        let all = document.findString("e", withOptions: .caseInsensitive)
        try #require(all.count > 200)
        let find = ReaderFind()
        find.open(in: document)
        find.search("e", in: document)
        let generation = find.generation
        for match in all { find.receiveMatch(match, generation: generation) }
        #expect(find.matches.count == all.count)
        #expect(find.highlightPublications <= 2, "Every match rebuilt the page highlights: \(find.highlightPublications)")
        find.receiveEnd(generation: generation)
        #expect(find.highlighted.count == all.count)
        #expect(find.highlightPublications <= 3)
    }

    @Test func findMarksEachMatchingPageOnceAndClearsOnQueryChange() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        try await finish(find)

        #expect(find.matchingPages == [0, 1])
        find.search("quartz", in: document)
        #expect(find.matchingPages.isEmpty)
        try await finish(find)
        #expect(find.matchingPages.isEmpty)
        find.search("evening", in: document)
        try await finish(find)
        #expect(find.matchingPages == [1])
        find.close()
        #expect(find.matchingPages.isEmpty)
    }

    @Test func replacingQueryAndClosingClearMatches() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        find.search("quartz", in: document)
        try await finish(find)
        #expect(find.matches.isEmpty)
        #expect(find.countText == "No results")

        find.search("tide", in: document)
        try await finish(find)
        find.close()
        #expect(find.matches.isEmpty)
        #expect(find.currentMatch == nil)
        #expect(find.countText == nil)
        #expect(find.query == "tide")

        // Reopening repeats the last query at once; only typing waits for a pause.
        find.open(in: document)
        #expect(document.isFinding)
        try await finish(find)
        #expect(find.countText == "1 of 3")

        find.search("", in: document)
        #expect(find.matches.isEmpty)
        #expect(find.countText == nil)
    }

    @Test func findStaysOpenAcrossReloadAndClosesOnTabSwitch() async throws {
        try await withTestModel { model in
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture().write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }

            let item = ViewerItem(id: "reader-reload", title: "Estuary field notes.pdf", fileURL: url)
            model.viewerItem = item
            let find = ReaderFind()
            find.open(in: nil)
            find.search("tide", in: nil)

            let bounds = CGRect(x: 0, y: 0, width: 680, height: 760)
            let host = NSHostingView(rootView: FileViewerHost(onToggleFull: {}, find: find).environment(model))
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }

            @MainActor func waitUntil(_ condition: () -> Bool) async throws {
                for _ in 0..<200 {
                    host.layoutSubtreeIfNeeded()
                    if condition() { return }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try #require(condition(), "Reader state did not settle")
            }

            @MainActor func findField(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.stringValue == "tide" { return field }
                return view.subviews.lazy.compactMap { findField(in: $0) }.first
            }

            try await waitUntil { find.countText == "1 of 3" }
            let field = try #require(findField(in: host))

            var reloading = item
            reloading.fileURL = nil
            model.viewerItem = reloading
            try await waitUntil { find.matches.isEmpty }
            #expect(find.isOpen)
            #expect(findField(in: host) === field)
            #expect(find.query == "tide")

            model.viewerItem = item
            try await waitUntil { find.countText == "1 of 3" }
            #expect(findField(in: host) === field)

            model.viewerItem = ViewerItem(id: "reader-other", title: "Other.pdf", fileURL: url)
            try await waitUntil { !find.isOpen }
            #expect(findField(in: host) == nil)
        }
    }

    @Test func onlyTheCurrentSearchGenerationUpdatesState() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let selection = try #require(document.findString("tide", withOptions: .caseInsensitive).first)
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        let earlier = find.generation
        find.search("quartz", in: document)
        #expect(find.generation != earlier)

        find.receiveMatch(selection, generation: earlier)
        find.receiveEnd(generation: earlier)
        #expect(find.isSearching)
        #expect(find.matches.isEmpty)
        #expect(find.countText == nil)

        find.receiveMatch(selection, generation: find.generation)
        #expect(find.isSearching)
        #expect(find.countText == "1 of 1")
        find.receiveEnd(generation: find.generation)
        #expect(!find.isSearching)
    }

    /// A long search reaches every page. That the count shows while it still runs is
    /// `onlyTheCurrentSearchGenerationUpdatesState`; polling a live PDFKit search for it raced the search's end.
    @Test func aLongSearchFindsEveryMatch() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 400)))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)

        try await finish(find)
        #expect(find.matches.count == 400)
        #expect(find.countText == "1 of 400")
    }

    private func finish(_ find: ReaderFind) async throws {
        for _ in 0..<200 where find.isSearching {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!find.isSearching)
    }
}

/// The fixture written to a new temporary `.pdf`; the caller removes it.
@MainActor
func writeFindFixturePDF(pages: Int? = nil, landscape: Bool = false, slideCitations: [String] = []) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
    try readerFindFixture(pages: pages, landscape: landscape, slideCitations: slideCitations).write(to: url)
    return url
}

@MainActor
func readerFindFixture(pages: Int? = nil, landscape: Bool = false, slideCitations: [String] = []) -> Data {
    let output = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: landscape ? 720 : 540, height: landscape ? 405 : 680)
    let consumer = CGDataConsumer(data: output)!
    let context = CGContext(consumer: consumer, mediaBox: &bounds, nil)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    func line(_ text: String, y: CGFloat, font: NSFont) {
        (text as NSString).draw(at: CGPoint(x: 42, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.black])
    }
    let body = NSFont(name: "Times New Roman", size: 15) ?? .systemFont(ofSize: 15)

    if let pages {
        for number in 1...pages {
            context.beginPDFPage(nil)
            if landscape {
                line("Coastal survey", y: 280, font: .boldSystemFont(ofSize: 32))
                line("Slide \(number): the tide table for the estuary.", y: 230, font: body)
                if number == 1 {
                    for (index, citation) in slideCitations.enumerated() {
                        line(citation, y: 195 - CGFloat(index) * 24, font: body)
                    }
                }
            } else {
                line("Page \(number): the tide table for the estuary.", y: 520, font: body)
            }
            context.endPDFPage()
        }
        NSGraphicsContext.restoreGraphicsState()
        context.closePDF()
        return output as Data
    }

    context.beginPDFPage(nil)
    line("Estuary field notes", y: 579, font: .boldSystemFont(ofSize: 25))
    line("Tide measurements began at dawn, before the first crossing.", y: 520, font: body)
    line("We returned at low tide to compare the marks on the rocks.", y: 494, font: body)
    line("The remaining samples were collected from the shaded pools.", y: 468, font: body)
    context.endPDFPage()

    context.beginPDFPage(nil)
    line("The evening tide reached the lower trail.", y: 520, font: body)
    context.endPDFPage()

    NSGraphicsContext.restoreGraphicsState()
    context.closePDF()
    return output as Data
}
