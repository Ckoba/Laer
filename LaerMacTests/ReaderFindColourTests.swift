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
    func tokensHoldTheOwnersColours(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        #expect(try hex(tokens.findMatch) == 0xFFFF54)
        #expect(try hex(tokens.findCurrentMatch) == 0xF19B4A)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func darkTextIsReadableOnBothFills(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        // Pages are drawn on white in both appearances, so the text is the document's own ink.
        let inks: [(String, Double)] = [
            ("black", 0), ("light-mode text token", try luminance(NewUITokens(scheme: .light).text))
        ]
        for (fillName, fill) in [("other match", tokens.findMatch), ("current match", tokens.findCurrentMatch)] {
            for (inkName, ink) in inks {
                let ratio = contrast(ink, try luminance(fill))
                #expect(ratio >= 4.5, "\(inkName) on \(fillName) has \(ratio):1, needs 4.5:1")
            }
        }
    }

    /// The page markers keep the blue: yellow and orange fail 3:1 on the light stage the markers sit on.
    @Test func pageMarkersStayBlueBecauseTheFillsDisappearOnLight() throws {
        let tokens = NewUITokens(scheme: .light)
        let stage = try luminance(.white)
        #expect(contrast(try luminance(tokens.findMatch), stage) < 3)
        #expect(contrast(try luminance(tokens.findCurrentMatch), stage) < 3)
        for (scheme, backdrop) in [(ColorScheme.light, UInt32(0xFFFFFF)), (.dark, UInt32(0x191919))] {
            let blue = try luminance(Color.readerFindMatch, scheme: scheme)
            #expect(contrast(blue, try luminance(hex: backdrop)) >= 3, "Blue marker on \(scheme) stage")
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
        let window = NSWindow(contentRect: view.frame, styleMask: [], backing: .buffered, defer: true)
        window.contentView = view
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

    private func luminance(hex rgb: UInt32) throws -> Double {
        luminance(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    private func luminance(_ color: Color, scheme: ColorScheme = .light) throws -> Double {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var rgb: NSColor?
        appearance?.performAsCurrentDrawingAppearance { rgb = NSColor(color).usingColorSpace(.sRGB) }
        let resolved = try #require(rgb)
        return luminance(red: resolved.redComponent, green: resolved.greenComponent, blue: resolved.blueComponent)
    }

    private func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private func contrast(_ first: Double, _ second: Double) -> Double {
        (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}
