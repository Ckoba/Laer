import AppKit
import PDFKit
import SwiftUI
import Testing
@testable import Laer

/// Owner rule: in the reader's Find the current match is #F19B4A and every other match #FFFF54,
/// in light and dark, with the document's dark text staying readable on both.
@MainActor
struct ReaderFindColourTests {

    @Test(arguments: [ColorScheme.light, .dark])
    func darkTextIsReadableOnBothFills(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        // Pages are drawn on white in both appearances, so the text is the document's own ink.
        let inks: [(String, SRGB)] = [
            ("black", SRGB(hex: 0)), ("light-mode text token", try SRGB(NewUITokens(scheme: .light).text))
        ]
        for (fillName, fill) in [("other match", tokens.findMatch), ("current match", tokens.findCurrentMatch)] {
            for (inkName, ink) in inks {
                expectContrast(ink, try SRGB(fill), 4.5, "\(inkName) on \(fillName)")
            }
        }
    }

    /// The page markers keep the blue: yellow and orange fail 3:1 on the light stage the markers sit on.
    @Test func pageMarkersStayBlueBecauseTheFillsDisappearOnLight() throws {
        let tokens = NewUITokens(scheme: .light)
        let stage = SRGB(hex: 0xFFFFFF)
        #expect(try SRGB(tokens.findMatch).contrast(with: stage) < 3)
        #expect(try SRGB(tokens.findCurrentMatch).contrast(with: stage) < 3)
        for (scheme, backdrop) in [(ColorScheme.light, UInt32(0xFFFFFF)), (.dark, UInt32(0x191919))] {
            expectContrast(try SRGB(Color.readerFindMatch, in: scheme), SRGB(hex: backdrop), 3, "Blue marker on the \(scheme) stage")
        }
    }

    @Test func currentMatchGetsItsFillAndTheRestGetTheOther() throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let matches = document.findString("tide", withOptions: .caseInsensitive)
        try #require(matches.count == 3)

        let view = LaerPDFView(frame: NSRect(x: 0, y: 0, width: 540, height: 1500))
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        let window = unshownWindow(view, view.frame.width, view.frame.height, [], deferred: true)
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()

        let tokens = NewUITokens(scheme: .light)
        #expect(try hex(Color(nsColor: view.currentFindMark.fill)) == hex(tokens.findCurrentMatch))
        #expect(try hex(Color(nsColor: view.findMarks.fill)) == hex(tokens.findMatch))

        view.showFindMatches(matches)
        for current in matches.indices {
            view.showCurrentFindMatch(matches[current])
            let currentLines = matches[current].selectionsByLine().count
            let otherLines = matches.indices.filter { $0 != current }
                .reduce(0) { $0 + matches[$1].selectionsByLine().count }
            #expect(view.currentFindMark.rects.count == currentLines, "Current match \(current)")
            #expect(view.findMarks.rects.count == otherLines, "Other matches while \(current) is current")
        }
    }

    private func hex(_ color: Color) throws -> UInt32 {
        let rgb = try #require(NSColor(color).usingColorSpace(.sRGB))
        func byte(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
    }
}
