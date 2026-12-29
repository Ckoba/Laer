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
    func disabledChromeInkIsClearlyWeakerThanIdleInk(scheme: ColorScheme, glass: UInt32) throws {
        let surface = SRGB(hex: glass)
        let idle = try SRGB(Color.readerChromeSecondary, in: scheme).contrast(with: surface)
        let disabled = try SRGB(Color.readerChromeDisabled, in: scheme).contrast(with: surface)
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
}
