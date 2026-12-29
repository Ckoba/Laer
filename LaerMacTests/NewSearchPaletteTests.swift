import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// The redesigned search palette's own rules: what each result's glyph says, how its date reads,
/// and that its text and graphics stay readable on the glass in both appearances.
@MainActor
struct NewSearchPaletteTests {
    private func hit(_ kind: SearchKind, title: String = "Item", resource: Resource? = nil, ext: String? = nil) -> SearchHit {
        SearchHit(id: "\(kind)-\(title)", kind: kind, title: title, fileExtension: ext, resource: resource)
    }

    @Test func filesAreColouredByTheirType() {
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Notes.pdf", ext: "pdf")) == .pdf)
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Deck.PPTX", ext: "PPTX")) == .slides)
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Data.xlsx", ext: "xlsx")) == .sheet)
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Map.png", ext: "png")) == .image)
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Essay.docx", ext: "docx")) == .text)
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Archive.zip", ext: "zip")) == .file)
        #expect(NewSearchPalette.hue(for: hit(.material, title: "Clip.mp4", ext: "mp4")) == .video)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func aFilesGlyphHasTheColourItHasEverywhereElse(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let appearance = try #require(NSAppearance(named: scheme == .dark ? .darkAqua : .aqua))
        let cases: [(NewSearchPalette.Hue, String)] = [
            (.pdf, "Notes.pdf"), (.slides, "Deck.pptx"), (.sheet, "Data.xlsx"), (.text, "Essay.docx"),
            (.video, "Clip.mp4"), (.image, "Map.png"), (.file, "Archive.zip"),
        ]
        for (hue, name) in cases {
            var palette: SRGB?
            appearance.performAsCurrentDrawingAppearance { palette = try? SRGB(NewSearchPalette.glyphColor(hue)) }
            var shared: SRGB?
            appearance.performAsCurrentDrawingAppearance { shared = try? SRGB(tokens.fileKindColor(fileName: name)) }
            // Light is a hair deeper so the glyph keeps 3:1 on the highlighted row.
            let drift = zip(try #require(palette).channels, try #require(shared).channels).map { abs($0 - $1) }
            #expect(drift.max() ?? 1 < 0.03, "\(hue), \(scheme)")
        }
    }

    @Test func aFileWithNoExtensionKeepsThePlainDocumentIconAndNeutralColour() {
        #expect(Symbol.file(fileName: "Handout") == Symbol.material)
        #expect(Symbol.file(extension: nil) == Symbol.material)
        for scheme in [ColorScheme.light, .dark] {
            let tokens = NewUITokens(scheme: scheme)
            #expect(tokens.fileKindColor(fileName: "Handout") == tokens.fileKindColor(fileName: "Archive.zip"))
        }
    }

    @Test func aMatchInsideADocumentTakesTheDocumentsHue() {
        var page = hit(.material, title: "Reading.pdf", ext: "pdf")
        page.document = SearchDocumentPosition(resourceKey: "r", version: "v1", page: 3, recognizedText: nil)
        #expect(NewSearchPalette.hue(for: page) == .pdf)
    }

    @Test func fileMarkersUseTheCurrentBytesAndTheMatchingPage() async throws {
        try await withTestModel { model in
            await model.content.loadFolder(courseId: 11, folderId: nil)
            let folder = AppModel.folderKey(courseId: 11, folderId: nil)
            let resource = try #require(model.content.resources[folder]?.first { $0.elementId == 702 })
            let file = SearchHit(resource: resource, courseId: 11, context: nil)
            #expect(!NewSearchPalette.fileMarkers(for: file, in: model).saved)

            await model.files.download(resource)
            let asset = try #require(model.files.saved[resource.id])
            #expect(NewSearchPalette.fileMarkers(for: file, in: model).saved)
            var hit = file
            hit.document = SearchDocumentPosition(resourceKey: resource.id, version: asset.relativePath,
                                                  page: 0, recognizedText: true)
            let page = NewSearchPalette.fileMarkers(for: hit, in: model)
            #expect(page.saved)
            #expect(page.recognizedText)
            #expect(page.location == "Page 1")

            hit.fileExtension = "PPTX"
            hit.document = SearchDocumentPosition(resourceKey: resource.id, version: "older-copy", page: 8)
            let slide = NewSearchPalette.fileMarkers(for: hit, in: model)
            #expect(!slide.saved)
            #expect(!slide.recognizedText)
            #expect(slide.location == "Slide 9")

            let url = try #require(model.account?.files.store.fileURLIfPresent(for: asset))
            try FileManager.default.removeItem(at: url)
            #expect(!NewSearchPalette.fileMarkers(for: file, in: model).saved)
        }
    }

    @Test func aFilesNameShowsWithoutItsExtension() {
        #expect(NewSearchPalette.displayTitle(for: hit(.material, title: "Syllabus.pdf", ext: "pdf")) == "Syllabus")
        #expect(NewSearchPalette.displayTitle(for: hit(.material, title: "Week 3. Slides.final.PPTX")) == "Week 3. Slides.final")
        #expect(NewSearchPalette.displayTitle(for: hit(.material, title: "Chapter 2.5")) == "Chapter 2.5")
        #expect(NewSearchPalette.displayTitle(for: hit(.material, title: "Reading list")) == "Reading list")
        // Only files lose it: other kinds keep the title they were given.
        #expect(NewSearchPalette.displayTitle(for: hit(.plan, title: "Plan v1.draft")) == "Plan v1.draft")
        #expect(NewSearchPalette.displayTitle(for: hit(.message, title: "Re: notes.pdf")) == "Re: notes.pdf")
    }

    @Test func aDateReadsInTheUsersLocaleWithoutTheCurrentYear() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        let earlier = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 12))!
        let older = calendar.date(from: DateComponents(year: 2025, month: 10, day: 27, hour: 12))!
        let english = Locale(identifier: "en_US")
        let danish = Locale(identifier: "da_DK")
        #expect(NewSearchPalette.dateText(earlier, now: now, locale: english, calendar: calendar) == "Nov 3")
        #expect(NewSearchPalette.dateText(earlier, now: now, locale: danish, calendar: calendar) == "3. nov.")
        #expect(NewSearchPalette.dateText(older, now: now, locale: english, calendar: calendar).contains("2025"))
    }

    @Test(arguments: [("Pacific/Auckland", "Nov 4"), ("America/Los_Angeles", "Nov 3")])
    func aDateIsTheDayInTheCalendarsTimeZone(zone: String, expected: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let evening = try Date("2026-11-03T18:00:00Z", strategy: .iso8601)
        #expect(NewSearchPalette.dateText(evening, now: evening, locale: Locale(identifier: "en_US"), calendar: calendar) == expected)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func paletteTextAndGlyphsStayReadableOnThePanel(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let appearance = try #require(NSAppearance(named: scheme == .dark ? .darkAqua : .aqua))
        // Worst cases behind the panel, under the dim: a white page, black and the window's own grounds.
        for backdrop in [Color.white, Color.black, tokens.canvas, tokens.card] {
            let dimmed = try SRGB(tokens.paletteScrim).over(SRGB(backdrop))
            let surface = try SRGB(tokens.floatingFill).over(dimmed)
            for (state, fill) in [("rest", Color.clear), ("selected", tokens.paletteSelection)] {
                let ground = try SRGB(fill).over(surface)
                let text = try SRGB(tokens.text).over(ground)
                #expect(text.contrast(with: ground) >= 4.5, "Text, \(state), \(scheme)")
                let muted = try SRGB(tokens.muted).over(ground)
                #expect(muted.contrast(with: ground) >= 4.5, "Secondary text, \(state), \(scheme)")
                for hue in NewSearchPalette.Hue.allCases {
                    // The glyph stands alone on the row, with no tile behind it.
                    var colour: SRGB?
                    appearance.performAsCurrentDrawingAppearance {
                        colour = try? SRGB(NewSearchPalette.glyphColor(hue))
                    }
                    let ink = try #require(colour).over(ground)
                    #expect(ink.contrast(with: ground) >= 3, "\(hue) glyph, \(state), \(scheme)")
                }
            }
        }
    }

    /// Search closes on a click beside it. A click on its own empty space, between the controls, must not get through.
    @Test func aClickOnThePanelsEmptySpaceStaysOnThePanel() async throws {
        final class Clicks { var beneath = 0 }
        let clicks = Clicks()
        let page = ZStack {
            Button { clicks.beneath += 1 } label: { Color.black.contentShape(Rectangle()) }.buttonStyle(.plain)
            Color.clear.frame(width: 200, height: 100).modifier(NewPaletteSurface())
        }
        let hosted = NewMessagesLayoutTests.Hosted(page, width: 400, height: 300)
        // A window that is not on screen passes no clicks on.
        hosted.window.orderBack(nil)
        defer { hosted.window.orderOut(nil); hosted.close() }
        hosted.host.layoutSubtreeIfNeeded()
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                hosted.window.sendEvent(try NSEvent.mouse(type, at: CGPoint(x: x, y: y), in: hosted.window))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await click(20, 20)
        #expect(clicks.beneath == 1, "a click beside the panel reaches what is beneath")
        try await click(200, 150)
        #expect(clicks.beneath == 1, "a click on the panel went through it")
    }

    /// The keyboard's Delete key first empties the field; pressed again, it takes the course away.
    @Test func deleteInAnEmptySearchRemovesTheCourse() async throws {
        try await withTestModel { model in
            let state = SearchReturnState(
                text: "a", scope: .course(11), kind: nil, fileType: nil, selectedID: nil, visibleCount: 60,
                localHits: [], onlineHits: [], onlineSummary: nil, expandedDocuments: []
            )
            let host = NSHostingView(rootView: CommandPalette(restoring: state).environment(model).environment(model.navigation))
            let window = unshownWindow(host, 900, 700)
            defer { window.contentView = nil }
            @MainActor func namesTheCourse() -> Bool {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.texts(in: host).contains { $0.contains("Searching in") }
            }
            await waitUntil { namesTheCourse() && window.firstResponder is NSTextView }
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            @MainActor func pressDelete() throws {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    window.sendEvent(try #require(NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
                        charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)))
                }
            }
            try pressDelete()
            await waitUntil { host.layoutSubtreeIfNeeded(); return editor.string.isEmpty }
            #expect(editor.string.isEmpty)
            #expect(namesTheCourse(), "The first press only edits the text")
            try pressDelete()
            await waitUntil { !namesTheCourse() }
            #expect(!namesTheCourse())
        }
    }

    /// Exactly one row is lit, the one Return opens, also after another kind is chosen and the arrows are used.
    @Test(arguments: [(2, SearchKind.material), (3, .plan)], [0, 2])
    func oneRowIsLitAfterChoosingAKind(tab: (number: Int, kind: SearchKind), downBefore: Int) async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            let index = try #require(model.account?.search.index)
            for kind in [SearchKind.plan, .material, .task] {
                try await index.update(group: "lit-\(kind.rawValue)", hits: (1...6).map { hit(kind, title: "Zebra \(kind.rawValue) \($0)") }, complete: true)
            }
            let host = NSHostingView(rootView: CommandPalette().environment(model).environment(model.navigation))
            let window = unshownWindow(host, 900, 900)
            defer { window.contentView = nil }
            await waitUntil { host.layoutSubtreeIfNeeded(); return window.firstResponder is NSTextView }
            let editor = try #require(window.firstResponder as? NSTextView)

            /// Each result in view: whether VoiceOver hears it as selected, and whether its fill is drawn.
            @MainActor func rows() -> [(id: String, spoken: Bool, lit: Bool)] {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return [] }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
                let found = AccessibilityTree.elements(in: host).compactMap { element -> (String, Bool, CGRect)? in
                    guard let id = element.accessibilityIdentifier?(), id.hasPrefix("search.result."), element.accessibilityRole?() == .button,
                          let frame = element.accessibilityFrame?() else { return nil }
                    return (id, element.isAccessibilitySelected?() == true, host.convert(window.convertFromScreen(frame), from: nil))
                }
                func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                    bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
                }
                return found.filter { host.bounds.contains($0.2) }.map { id, spoken, frame in
                    // The row's fill against the panel just outside it.
                    (id, spoken, abs(brightness(frame.minX + 4, frame.midY) - brightness(frame.minX - 5, frame.midY)) > 0.01)
                }
            }
            @MainActor func check(_ row: Int, _ what: String) async throws {
                var last: [(id: String, spoken: Bool, lit: Bool)] = []
                for _ in 0..<40 {
                    last = rows()
                    if last.count > row, last.enumerated().allSatisfy({ $0.element.lit == ($0.offset == row) && $0.element.spoken == ($0.offset == row) }) { return }
                    try await Task.sleep(for: .milliseconds(10))
                }
                Issue.record("\(what), row \(row) alone should be lit: \(last.map { "\($0.id) \($0.spoken) \($0.lit)" })")
            }
            @MainActor func down() throws {
                window.sendEvent(try NSEvent.key(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125, [.numericPad, .function], in: window))
            }

            editor.insertText("zebra", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await check(0, "under All")
            for _ in 0..<downBefore { try down() }
            try await check(downBefore, "under All after Down")
            #expect(window.performKeyEquivalent(with: try NSEvent.key("\(tab.number)", tab.number == 2 ? 19 : 20, .command, in: window)))
            await waitUntil { !rows().isEmpty && rows().allSatisfy { $0.id.contains(tab.kind.rawValue) } }
            try await check(0, "under \(tab.kind)")
            try down()
            try await check(1, "under \(tab.kind) after Down")
            try down()
            try await check(2, "under \(tab.kind) after Down twice")
        }
    }
}
