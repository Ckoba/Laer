import AppKit
import SwiftUI
import Testing
@testable import Laer

/// The Course colours (owner, 7 Dec 2026: more colour, still passing): graphics reach 3:1 and text 4.5:1
/// on the surface they sit on, in light and dark.
@MainActor
struct NewCourseTokenContrastTests {
    private func luminance(_ color: Color) throws -> Double {
        let rgb = try #require(NSColor(color).usingColorSpace(.sRGB))
        func linear(_ v: CGFloat) -> Double {
            let c = Double(v)
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    private func contrast(_ a: Color, _ b: Color) throws -> Double {
        let (x, y) = (try luminance(a), try luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func fileKindHuesReachGraphicContrastOnTheCanvasAndTheRaisedCard(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let kinds: [NewCourseFileKind] = [.folder, .link, .slides, .sheet, .video, .pdf, .document, .page, .other]
        for kind in kinds {
            for (surfaceName, surface) in [("canvas", tokens.canvas), ("card", tokens.card)] {
                let ratio = try contrast(tokens.courseKindColor(kind), surface)
                #expect(ratio >= 3, "\(kind) on \(surfaceName), \(scheme): \(ratio):1")
            }
            // Past plans use quieter hues, which still sit on the canvas only.
            let past = try contrast(tokens.courseKindColor(kind, past: true), tokens.canvas)
            #expect(past >= 3, "past \(kind), \(scheme): \(past):1")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func textStepsStayReadable(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let onCanvas: [(String, Color)] = [
            ("past topic", tokens.coursePastTopic), ("past title", tokens.coursePastTitle),
            ("past file", tokens.coursePastFile), ("past muted", tokens.coursePastMuted),
        ]
        for (name, color) in onCanvas {
            let ratio = try contrast(color, tokens.canvas)
            #expect(ratio >= 4.5, "\(name) on canvas, \(scheme): \(ratio):1")
        }
        for (name, color) in [("card muted", tokens.courseCardMuted), ("card time", tokens.courseCardTime)] {
            let ratio = try contrast(color, tokens.card)
            #expect(ratio >= 4.5, "\(name) on card, \(scheme): \(ratio):1")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func overdueTextStaysReadableOnTaskRows(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let canvas = try #require(NSColor(tokens.canvas).usingColorSpace(.sRGB))
        #expect(try contrast(tokens.courseOverdue, tokens.canvas) >= 4.5)
        for fill in [tokens.hover, tokens.press, tokens.focus] {
            let overlay = try #require(NSColor(fill).usingColorSpace(.sRGB))
            let background = try #require(canvas.blended(withFraction: overlay.alphaComponent, of: overlay.withAlphaComponent(1)))
            #expect(try contrast(tokens.courseOverdue, Color(nsColor: background)) >= 4.5)
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func courseHueOnTheOverviewSelectionAndRailPasses(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        for id in 0..<4 {
            let colors = tokens.courseColors(for: id)
            #expect(try contrast(colors.hue, tokens.canvas) >= 3, "course hue \(id) as a rail tick, \(scheme)")
            // Overview rows: text on the course tint.
            #expect(try contrast(tokens.text, colors.tint) >= 4.5, "overview row on tint \(id), \(scheme)")
            #expect(try contrast(tokens.courseInk, colors.tint) >= 4.5, "ink on tint \(id), \(scheme)")
        }
    }

    /// The shared sliding pill behind the course tabs and the notification filters: its label is text, so it
    /// reaches 4.5:1 on the pill, selected or focused, in light and dark (Codex review, 8 Dec 2026).
    @Test(arguments: [ColorScheme.light, .dark])
    func theFilterPillsLabelStaysReadable(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        for (selected, focused) in [(true, false), (true, true), (false, true)] {
            let ink = tokens.notificationFilterInk(selected: selected, focused: focused, hovered: false)
            // A see-through fill is read where it sits, on the canvas.
            let canvas = try #require(NSColor(tokens.canvas).usingColorSpace(.sRGB))
            let fill = try #require(NSColor(tokens.notificationFilterFill(selected: selected, focused: focused, pressed: false, hovered: false))
                .usingColorSpace(.sRGB))
            let seen = try #require(canvas.blended(withFraction: fill.alphaComponent, of: fill.withAlphaComponent(1)))
            let ratio = try contrast(ink, Color(nsColor: seen))
            #expect(ratio >= 4.5, "selected \(selected), focused \(focused), \(scheme): \(ratio):1")
        }
    }
}
