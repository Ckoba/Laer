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

    @Test func courseFileKindsUseTheSharedIconMap() {
        for name in ["Slides.pptx", "Paper.pdf", "Notes.docx", "Data.xlsx", "Clip.mp4", "Handout"] {
            let kind = NewCourseFileKind(fileName: name)
            #expect(kind.symbol == Symbol.file(for: kind), "\(name)")
        }
        #expect(NewCourseFileKind.slides.symbol == Symbol.slides)
        #expect(NewCourseFileKind.pdf.symbol == Symbol.pdf)
    }

    @Test func aMatchInsideADocumentTakesTheDocumentsHue() {
        var page = hit(.material, title: "Reading.pdf", ext: "pdf")
        page.document = SearchDocumentPosition(resourceKey: "r", version: "v1", page: 3, recognizedText: nil)
        #expect(NewSearchPalette.hue(for: page) == .pdf)
    }

    @Test func fileMarkersUseTheCurrentBytesAndTheMatchingPage() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let folder = AppModel.folderKey(courseId: 11, folderId: nil)
            let resource = try #require(model.resources[folder]?.first { $0.elementId == 702 })
            let file = SearchHit(resource: resource, courseId: 11, context: nil)
            #expect(!NewSearchPalette.fileMarkers(for: file, in: model).saved)

            await model.download(resource)
            let asset = try #require(model.savedAssets[resource.id])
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

            let url = try #require(model.downloads?.fileURLIfPresent(for: asset))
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

    @Test func aCourseTokenShowsTheCoursesInitials() {
        #expect(NewSearchPalette.monogram("Marine Ecology", locale: Locale(identifier: "en_US")) == "ME")
        #expect(NewSearchPalette.monogram("Statistics", locale: Locale(identifier: "en_US")) == "ST")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func paletteTextAndGlyphsStayReadableOnTheGlass(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let appearance = try #require(NSAppearance(named: scheme == .dark ? .darkAqua : .aqua))
        // Worst cases behind the glass, under the dim: a white page, black and the window's own grounds.
        for backdrop in [Color.white, Color.black, tokens.canvas, tokens.card] {
            let dimmed = try SRGB(tokens.paletteScrim).over(SRGB(backdrop))
            let surface = try SRGB(tokens.paletteGlass).over(dimmed)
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

    private struct SRGB {
        let channels: [Double]
        let alpha: Double

        init(_ color: Color) throws {
            let rgb = try #require(NSColor(color).usingColorSpace(.sRGB))
            channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            alpha = rgb.alphaComponent
        }

        private init(channels: [Double]) {
            self.channels = channels
            alpha = 1
        }

        func over(_ background: SRGB) -> SRGB {
            SRGB(channels: zip(channels, background.channels).map { $0 * alpha + $1 * (1 - alpha) })
        }

        func contrast(with other: SRGB) -> Double {
            let first = luminance
            let second = other.luminance
            return (max(first, second) + 0.05) / (min(first, second) + 0.05)
        }

        private var luminance: Double {
            let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
    }
}
