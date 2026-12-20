import AppKit
import SwiftUI
import Testing
@testable import Laer

/// Small rules for what the reader's chrome and drawers say about their own state.
@MainActor
struct ReaderSurfaceStateTests {
    /// An unavailable control (Focus on a website-only file or a New tab) must read as unavailable at a glance:
    /// the idle ink passes 4.5:1 on the glass, the disabled one falls well under 3:1.
    @Test(arguments: [(ColorScheme.light, UInt32(0xF7F7F7)), (.dark, UInt32(0x303030))])
    func disabledChromeInkIsClearlyWeakerThanIdleInk(scheme: ColorScheme, glass: UInt32) {
        let surface = luminance(hex: glass)
        let idle = contrast(luminance(Color.readerChromeSecondary, scheme: scheme), surface)
        let disabled = contrast(luminance(Color.readerChromeDisabled, scheme: scheme), surface)
        #expect(idle >= 4.5, "Idle ink has \(idle):1 in \(scheme)")
        #expect(disabled < 3, "Disabled ink has \(disabled):1 in \(scheme)")
        #expect(disabled > 1.5, "Disabled ink must stay visible in \(scheme)")
    }

    /// An empty Outline says "No outline" on its own; repeating the page count above it adds nothing.
    @Test func pageCountStaysOnPagesAndOnAnOutlineThatHasRows() {
        #expect(ReaderPageDrawer.showsPageCount(section: .pages, hasOutline: false))
        #expect(ReaderPageDrawer.showsPageCount(section: .pages, hasOutline: true))
        #expect(ReaderPageDrawer.showsPageCount(section: .outline, hasOutline: true))
        #expect(!ReaderPageDrawer.showsPageCount(section: .outline, hasOutline: false))
    }

    private func luminance(hex rgb: UInt32) -> Double {
        luminance(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    private func luminance(_ color: Color, scheme: ColorScheme) -> Double {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var rgb: NSColor?
        appearance?.performAsCurrentDrawingAppearance { rgb = NSColor(color).usingColorSpace(.sRGB) }
        let resolved = rgb ?? .black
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
