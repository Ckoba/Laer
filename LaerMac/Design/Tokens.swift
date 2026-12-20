import AppKit
import SwiftUI

// The only place in the app that holds colour, size, type and motion values.

enum Space {
    static let s2: CGFloat = 2
    static let s4: CGFloat = 4
    static let s6: CGFloat = 6
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
    static let s48: CGFloat = 48
    /// Row text from the edge of its fill (the redesigned interface's lists and sidebar).
    static let rowInset: CGFloat = s8
    /// The inner padding of a popover, card or panel.
    static let cardPad: CGFloat = s12
    /// Between sections of one page.
    static let section: CGFloat = s16
    /// Between larger blocks of one page.
    static let block: CGFloat = s24
    /// A redesigned page's edge, a little tighter than the classic `page` (owner, 10 Dec 2026: "zoomed
    /// out a little"). Home keeps its own inset for the 13-inch fit.
    static let pageEdge: CGFloat = 20
    /// The one inset between a screen's edge and its title, cards and row text.
    static let page: CGFloat = 24
}

/// Circles use `Circle()`, never a radius; a bar whose ends are half its height uses `Capsule()`.
/// The redesigned interface uses five radii (owner, 10 Dec 2026): `chip` 4, `small` 6, `m` 8,
/// `popover` 12, `card` 20. `s`, `l` and `panel` belong to the classic interface.
enum Radius {
    /// Chips and tiny fills.
    static let chip: CGFloat = 4
    /// Small controls and hover fills inside rows, the sidebar's course badge.
    static let small: CGFloat = 6
    /// Rows, buttons and fields: the default.
    static let m: CGFloat = 8
    /// Popovers, inner panels, the inspector.
    static let popover: CGFloat = 12
    /// A screen's one raised card.
    static let card: CGFloat = 20
    static let s: CGFloat = 5
    static let l: CGFloat = 14
    /// The inner container and the palette.
    static let panel: CGFloat = 16
}

enum Size {
    static let control: CGFloat = 28
    static let controlSmall: CGFloat = 24
    /// A floating glass bar (Home's notification filter, Messages' search): the one taller control.
    static let controlGlass: CGFloat = 34
    /// A dense list row in the redesigned interface (files, resources, pinned plans).
    static let listRowCompact: CGFloat = 28
    static let icon: CGFloat = 16
    static let iconSmall: CGFloat = 12
    static let readingColumn: CGFloat = 720
    /// Pages fill their pane with `contentInset` on both sides, so there is no column cap.
    static let contentMax: CGFloat = .infinity
    /// The measure of running prose only (rich-text bodies, plan descriptions, updates, messages,
    /// text areas), leading-aligned with `.readingWidth()`. Titles, tabs and rows fill the page.
    static let readingMax: CGFloat = 760
    /// The one inset between a screen's edge and its title, cards and row text.
    static let contentInset: CGFloat = Space.page
    static let firstWindowButtonCenter: CGFloat = 20
    static let topBar: CGFloat = 44
    /// The source list's default width; the person can drag it between `sidebarMin` and `sidebarMax`.
    static let sidebar: CGFloat = 220
    static let sidebarMin: CGFloat = 180
    static let sidebarMax: CGFloat = 280
    static let sidebarIconSlot: CGFloat = 24
    /// A course's tab row in the source list: a smaller icon slot than its course's badge.
    static let sidebarChildIconSlot: CGFloat = 20
    /// How far a course's tab rows sit in from the course's own row (owner, 10 Dec 2026: less indented,
    /// with a tree guide; the native source-list step).
    static let sidebarChildIndent: CGFloat = 16
    /// The height of a source-list row's fill; rows are `Space.s4` apart.
    static let sidebarRow: CGFloat = 28
    /// The height of a course's tab row; tab rows touch.
    static let sidebarChildRow: CGFloat = 28
    static let sidebarSymbol: CGFloat = 17
    static let courseMonogram: CGFloat = 22
    /// A list row's minimum height (`ListRow`).
    static let listRow: CGFloat = 44
    /// The one height of a page title's row, so every page's title sits on the same baseline.
    static let pageHeader: CGFloat = 32
    /// The frame's inset round the content card: the strip along the window's right and bottom
    /// edges, equal to the sidebar's row inset on the left.
    static let frameEdge: CGFloat = 8
    static let palette: CGFloat = 560
}

enum ReaderChrome {
    static let trailingInset: CGFloat = 14
    static let actionHeight: CGFloat = 36
    static let actionTarget: CGFloat = 26
    static let findTop: CGFloat = 48
    /// The row the floating actions occupy at the top of the reader. The document fills the reader
    /// under it, and keeps this much clear at rest.
    static let chromeHeight: CGFloat = 44
    static let findHeight: CGFloat = 38
    static let findWidth: CGFloat = 316
    static let countWidth: CGFloat = 76
    static let separatorHeight: CGFloat = 14
    static let separatorWidth: CGFloat = 0.5
    @MainActor static let queryFont = NSFont.systemFont(ofSize: 13, weight: .medium)
}

/// The one type scale (owner, 10 Dec 2026: "too many font sizes"): seven sizes and three weights,
/// 400 regular, 500 medium (control labels, names), 600 semibold (titles, unread, emphasis).
/// Content stays 14 and 12, titles 26; nothing is smaller than 11.
enum TypeScale {
    /// A page or card's hero title: lecture, Updates, material, inspector, next plan.
    static let display: CGFloat = 26
    /// A topic header.
    static let heading: CGFloat = 20
    /// A plan title, conversation header, popover or sheet title.
    static let subheading: CGFloat = 16
    /// Content: rows, descriptions, messages.
    static let body: CGFloat = 14
    /// Sidebar rows, buttons, tabs, menu items, field text.
    static let control: CGFloat = 13
    /// Times, dates, counts, secondary lines.
    static let caption: CGFloat = 12
    /// Badge and avatar initials, unread digits.
    static let micro: CGFloat = 11
    /// Three-letter initials when two courses share their first letters; smaller so every letter fits the badge.
    static let badgeCollision: CGFloat = 9.5
}

/// SF Symbol sizes, kept apart from text sizes so the two stop mixing.
enum GlyphSize {
    /// An inline marker beside caption text, a disclosure chevron.
    static let micro: CGFloat = 11
    /// A glyph in a control or button.
    static let control: CGFloat = 13
    /// A source-list row's glyph.
    static let sidebar: CGFloat = 14
    /// A list row's leading icon.
    static let row: CGFloat = 15
    /// An empty state's glyph.
    static let hero: CGFloat = 18
}

/// Interface text is 500, titles (15 and 17) 600, course text 400 (`body`).
/// `t11`, `t12` and `t13` sit on `TypeScale`; `t15`, `t17`, `title`, `group` and `groupCount` are the
/// classic interface's only, and the redesigned one uses `subheading` or `display` instead.
enum Type {
    static let courseMonogram: Font = .system(size: TypeScale.micro, weight: .semibold)
    static let t11: Font = .system(size: TypeScale.micro, weight: .medium)
    static let t12: Font = .system(size: TypeScale.caption, weight: .medium)
    static let t13: Font = control

    // The redesigned interface's scale (`TypeScale`) as fonts.
    static let display: Font = .system(size: TypeScale.display)
    static let heading: Font = .system(size: TypeScale.heading, weight: .semibold)
    static let subheading: Font = .system(size: TypeScale.subheading, weight: .semibold)
    static let control: Font = .system(size: TypeScale.control, weight: .medium)
    static let caption: Font = .system(size: TypeScale.caption)
    static let captionEmphasis: Font = .system(size: TypeScale.caption, weight: .medium)
    static let micro: Font = .system(size: TypeScale.micro, weight: .semibold)
    /// Course text and messages: what people read rather than scan.
    static let body: Font = .system(size: 13)
    static let t15: Font = .system(size: 15, weight: .semibold)
    static let t17: Font = .system(size: 17, weight: .semibold)
    /// A screen's own title (Home's date, Upcoming, a course name).
    static let title: Font = .system(size: 22, weight: .bold)
    /// Small uppercase-free group labels over sections, in the source list and on screens.
    static let section: Font = .system(size: 11, weight: .semibold)
    /// A list group's or page section's header, and the count after it (same size, regular).
    static let group: Font = .system(size: 15, weight: .semibold)
    static let groupCount: Font = .system(size: 15)
    static let mono12: Font = .system(size: 12, design: .monospaced)

    /// Extra spacing that brings 13pt text to a 1.45 line height.
    static let bodyLineSpacing: CGFloat = 3
}

extension Color {
    static let stage = dynamic(light: 0xFFFFFF, dark: 0x191919)
    static let chrome = dynamic(light: 0xF3F3F3, dark: 0x222222)
    /// The outer frame: the rail and top bar, and the thin strip along the right and bottom.
    static let rail = dynamic(light: 0xE2E2E2, dark: 0x2C2C2C)
    static let raised = dynamic(light: 0xF7F7F7, dark: 0x303030)
    static let border = dynamic(light: 0xE3E3E3, dark: 0x2E2E2E)
    static let borderStrong = dynamic(light: 0xCCCCCC, dark: 0x404040)
    static let text = dynamic(light: 0x1F1F1F, dark: 0xEDEDED)
    static let textMuted = dynamic(light: 0x6B6B6B, dark: 0x9E9E9E)
    static let readerFindMatch = dynamic(light: 0x285EAB, dark: 0x87BAFF)
    static let readerChromeSecondary = dynamic(light: 0x585858, dark: 0xB8B8B8)
    /// An unavailable reader control: dimmed well below the secondary ink so it cannot pass for an idle one
    /// (the system dims a disabled toolbar item to about a third).
    static let readerChromeDisabled = dynamic(light: 0xB4B4B4, dark: 0x6C6C6C)

    static let hover = dynamic(light: (0x000000, 0.05), dark: (0xFFFFFF, 0.06))
    static let selected = dynamic(light: (0x000000, 0.08), dark: (0xFFFFFF, 0.10))
    /// The source list and rail sit on the frame colour, where `selected` is faint: a clearly
    /// darker (lighter in dark) neutral wash for the chosen row, and a lighter one for hover.
    static let sidebarSelected = dynamic(light: (0x000000, 0.13), dark: (0xFFFFFF, 0.15))
    static let sidebarHover = dynamic(light: (0x000000, 0.06), dark: (0xFFFFFF, 0.07))
    /// The tree guide under an open course in the source list: a quiet structural line, like Finder's or
    /// Xcode's navigator. Decorative (the indent and the selected fill carry the hierarchy), so it sits
    /// below 3:1 on the rail on purpose.
    static let sidebarGuide = dynamic(light: (0x000000, 0.18), dark: (0xFFFFFF, 0.20))
    static let pressed = dynamic(light: (0x000000, 0.12), dark: (0xFFFFFF, 0.14))

    // Decision 0015: the person's system accent marks selection, focus, links, today and the
    // primary button; each course has its own hue; red stays for danger and overdue.
    /// Focus rings, links and the today marker.
    static let accent = Color(nsColor: .controlAccentColor)
    /// The primary button.
    static let accentFill = Color(nsColor: .controlAccentColor)
    /// A light neutral wash: today's column, quiet blocks.
    static let accentTint = dynamic(light: (0x000000, 0.05), dark: (0xFFFFFF, 0.07))
    /// Text on `accentFill`.
    static let onAccent = Color.white
    /// A disabled primary button's fill and label: the native disabled look.
    static let disabledFill = Color(nsColor: .quaternaryLabelColor)
    static let disabledLabel = Color(nsColor: .tertiaryLabelColor)
    /// The chosen segment in a segmented control, clearly lifted off its track in both themes.
    static let segmentSelected = dynamic(light: 0xFFFFFF, dark: 0x4A4A4A)
    /// A third text level, below `textMuted`: ended events, hints. Keeps WCAG AA (4.5:1) on `stage`:
    /// about 4.9:1 on white and 5.1:1 on the dark stage.
    static let textFaint = dynamic(light: 0x707070, dark: 0x8A8A8A)

    /// One hue per course, picked by course id so it stays the same between launches.
    static func course(_ id: Int) -> Color { coursePalette[((id % coursePalette.count) + coursePalette.count) % coursePalette.count] }

    /// Eight hues at 40 to 60 degrees apart on the colour wheel (HSL hue 28, 70, 128, 168, 208,
    /// 248, 288, 328), at one perceived lightness and chroma per theme (OKLCH 0.56 / 0.15 in light,
    /// 0.76 / 0.13 in dark), so they read as one calm family and keep at least 4:1 against the
    /// stage. Listed in steps of three round the wheel, so courses with neighbouring ids differ by
    /// 120 degrees or more, and no two entries are close. Red is left to danger.
    private static let coursePalette: [Color] = [
        dynamic(light: 0xB65500, dark: 0xF2985F), // orange, 28
        dynamic(light: 0x008F73, dark: 0x32CCAF), // teal, 168
        dynamic(light: 0x9953AB, dark: 0xD495E5), // purple, 288
        dynamic(light: 0x6A8000, dark: 0xA7BD58), // olive, 70
        dynamic(light: 0x1B77C8, dark: 0x6FB6FF), // blue, 208
        dynamic(light: 0xB24981, dark: 0xEE8DBD), // pink, 328
        dynamic(light: 0x2B8A36, dark: 0x79C77C), // green, 128
        dynamic(light: 0x7163C7, dark: 0xACA4FF), // indigo, 248
    ]

    static let scrim = dynamic(light: (0x000000, 0.35), dark: (0x000000, 0.55))
    static let shadowPopup = dynamic(light: (0x000000, 0.12), dark: (0x000000, 0.40))

    static let success = dynamic(light: 0x1E7F3C, dark: 0x4CC26B)
    /// A filled success control under white ink: deep enough for 4:1 against white in both appearances.
    static let successFill = dynamic(light: 0x1E7F3C, dark: 0x2A8C48)
    static let danger = dynamic(light: 0xC62828, dark: 0xFF6B60)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        dynamic(light: (light, 1), dark: (dark, 1))
    }

    private static func dynamic(light: (UInt32, CGFloat), dark: (UInt32, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (rgb, alpha) = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha)
        })
    }
}

enum Motion {
    static let press: Animation = .timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    static let fast: Animation = .timingCurve(0.2, 0, 0, 1, duration: 0.12)
    static let base: Animation = .timingCurve(0.2, 0, 0, 1, duration: 0.18)
    static let sidebarCollapse: Animation = .smooth(duration: 0.25)
    static let sidebarExpand: Animation = .smooth(duration: 0.32)
    static let slow: Animation = .timingCurve(0.2, 0, 0, 1, duration: 0.32)
    /// Strong ease-out for a clicked disclosure: a chevron turns and what it shows settles in one beat.
    static let disclosure: Animation = .timingCurve(0.23, 1, 0.32, 1, duration: 0.15)
    /// The same curve for the sign-in field moving between its stages.
    static let stage: Animation = .timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    /// The same curve for Home fading in after a clicked sign-in.
    static let revealSeconds: TimeInterval = 0.45
    static let reveal: Animation = .timingCurve(0.23, 1, 0.32, 1, duration: revealSeconds)
    /// A clicked swap of content in place: a filtered list, a settings pane, a confirmation.
    static let crossfade: Animation = .easeOut(duration: 0.15)
    /// The notification filter icons and the magnifier sliding as the search opens or closes. Gentle at
    /// both ends so the travel reads as motion, not a cut.
    static let searchSlide: Animation = .timingCurve(0.4, 0, 0.2, 1, duration: 0.45)
    /// The search field easing in after that slide; it is started late, in `NewHomeNotifications`.
    static let searchReveal: Animation = .timingCurve(0.2, 0, 0, 1, duration: 0.3).delay(0.25)
    /// A small control appearing beside a field, with a hint of settle.
    static let pop: Animation = .spring(duration: 0.2, bounce: 0.1)
    /// One spinner turn, in seconds. Linear; nothing else uses it.
    static let loopDuration: Double = 0.8
    /// How long a spinner waits before it shows.
    static let spinnerDelay: Duration = .milliseconds(180)
    /// How long the sign-in check stays before Home takes over: one beat to read it.
    static let signInCheckHold: Duration = .milliseconds(900)
    /// The longest Home's skeleton waits for a first read after sign-in; Home's own loading shows after.
    static let entrySkeletonLimit: Duration = .milliseconds(2500)
    /// How long Home shows on its own before a welcome or what's-new note joins it.
    static let onboardingDelay: Duration = .milliseconds(700)
}

/// Runs `body` animated, or without animation when Reduce Motion is on.
@MainActor
func withMotion(_ animation: Animation, reduceMotion: Bool, _ body: () -> Void) {
    if reduceMotion {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    } else {
        withAnimation(animation, body)
    }
}

/// `withMotion` for code outside a view, which reads Reduce Motion from the system.
@MainActor
func withSystemMotion(_ animation: Animation, _ body: () -> Void) {
    withMotion(animation, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, body)
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation?
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// Shows hover feedback immediately and fades it out, respecting Reduce Motion.
    func highlightOnHover(_ update: @escaping (Bool) -> Void) -> some View {
        onHover { hovering in
            if hovering {
                update(true)
            } else {
                withSystemMotion(Motion.fast) { update(false) }
            }
        }
    }

    /// `.animation(_:value:)` that turns off under Reduce Motion.
    func motion<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }

    /// The one shadow, for floating surfaces only.
    func floatShadow() -> some View {
        shadow(color: .shadowPopup, radius: 12, x: 0, y: 8)
    }
}
