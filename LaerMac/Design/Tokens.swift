import AppKit
import SwiftUI

// Plain numbers here and in `NewUITokens` are computed (`static var x: CGFloat { 8 }`), not stored: with a stored one, a new
// value recompiles every file that uses a token, about 90 of them, and with a computed one only this file.

enum Space {
    static var s2: CGFloat { 2 }
    static var s4: CGFloat { 4 }
    static var s6: CGFloat { 6 }
    static var s8: CGFloat { 8 }
    static var s12: CGFloat { 12 }
    static var s16: CGFloat { 16 }
    static var s24: CGFloat { 24 }
    static var s32: CGFloat { 32 }
    static var s48: CGFloat { 48 }
    /// Row text from the edge of its fill.
    static var rowInset: CGFloat { s8 }
    /// The inner padding of a popover, card or panel.
    static var cardPad: CGFloat { s12 }
    /// Between sections of one page.
    static var section: CGFloat { s16 }
    /// Between larger blocks of one page.
    static var block: CGFloat { s24 }
    /// A page's edge, a little tighter than `page` (owner, 10 Dec 2026: "zoomed
    /// out a little"). Home keeps its own inset for the 13-inch fit.
    static var pageEdge: CGFloat { 20 }
    /// The one inset between a screen's edge and its title, cards and row text.
    static var page: CGFloat { 24 }
}

/// Circles use `Circle()`, never a radius; a bar whose ends are half its height uses `Capsule()`.
/// The interface uses five radii (owner, 10 Dec 2026): `chip` 4, `small` 6, `m` 8,
/// `popover` 12, `card` 20. `s` is the sidebar's
/// disclosure button and `panel` the window's inner container.
enum Radius {
    /// Chips and tiny fills.
    static var chip: CGFloat { 4 }
    /// Small controls and hover fills inside rows, the sidebar's course badge.
    static var small: CGFloat { 6 }
    /// Rows, buttons and fields: the default.
    static var m: CGFloat { 8 }
    /// Popovers, inner panels, the inspector.
    static var popover: CGFloat { 12 }
    /// A screen's one raised card.
    static var card: CGFloat { 20 }
    static var s: CGFloat { 5 }
    /// The window's inner container.
    static var panel: CGFloat { 16 }
}

enum Size {
    static var control: CGFloat { 28 }
    static var controlSmall: CGFloat { 24 }
    /// A floating bar (Home's notification filter, Messages' search): the one taller control.
    static var controlFloating: CGFloat { 34 }
    /// A dense list row (files, resources, pinned plans).
    static var listRowCompact: CGFloat { 28 }
    static var icon: CGFloat { 16 }
    static var iconSmall: CGFloat { 12 }
    static var readingColumn: CGFloat { 720 }
    /// The measure of running prose only (rich-text bodies, plan descriptions, updates, messages,
    /// text areas), leading-aligned. Titles, tabs and rows fill the page.
    static var readingMax: CGFloat { 760 }
    /// The one inset between a screen's edge and its title, cards and row text.
    static var contentInset: CGFloat { Space.page }
    static var firstWindowButtonCenter: CGFloat { 20 }
    static var topBar: CGFloat { 44 }
    /// The source list's default width; the person can drag it between `sidebarMin` and `sidebarMax`.
    static var sidebar: CGFloat { 220 }
    static var sidebarMin: CGFloat { 180 }
    static var sidebarMax: CGFloat { 280 }
    static var sidebarIconSlot: CGFloat { 24 }
    /// A course's tab row in the source list: a smaller icon slot than its course's badge.
    static var sidebarChildIconSlot: CGFloat { 20 }
    /// How far a course's tab rows sit in from the course's own row (owner, 10 Dec 2026: less indented,
    /// with a tree guide; the native source-list step).
    static var sidebarChildIndent: CGFloat { 16 }
    /// The height of a source-list row's fill; rows are `Space.s4` apart.
    static var sidebarRow: CGFloat { 28 }
    /// The height of a course's tab row; tab rows touch.
    static var sidebarChildRow: CGFloat { 28 }
    /// A list row's minimum height (`ListRow`).
    static var listRow: CGFloat { 44 }
    /// The one height of a page title's row, so every page's title sits on the same baseline.
    static var pageHeader: CGFloat { 32 }
    /// The frame's inset round the content card: the strip along the window's right and bottom
    /// edges, equal to the sidebar's row inset on the left.
    static var frameEdge: CGFloat { 8 }
}

enum ReaderChrome {
    static var trailingInset: CGFloat { 14 }
    /// The reader's bar has the course head's height and line, so the two rows read as one across the divider.
    static var actionHeight: CGFloat { Size.control }
    static var actionTarget: CGFloat { Size.controlSmall }
    static var findTop: CGFloat { 44 }
    /// The row the floating actions occupy at the top of the reader. The document fills the reader
    /// under it, and keeps this much clear at rest.
    static var chromeHeight: CGFloat { 40 }
    static var findHeight: CGFloat { 34 }
    static var findWidth: CGFloat { 316 }
    static var countWidth: CGFloat { 76 }
    static var separatorHeight: CGFloat { 14 }
    /// One line weight, and a size per shape so all look equally large: wide, corner-to-corner and full-square shapes
    /// come out bigger than round ones at the same point size.
    static func glyph(_ symbol: String) -> Font {
        let size: CGFloat = switch symbol {
        case Symbol.readerFocus: 12
        case Symbol.close: 12.5
        case Symbol.readerExpand, Symbol.readerContract: 13
        case Symbol.markup: 14.5
        default: 13.5
        }
        return .system(size: size, weight: .regular)
    }
    static var separatorWidth: CGFloat { 0.5 }
    @MainActor static let queryFont = NSFont.systemFont(ofSize: 13, weight: .medium)
}

/// The one type scale (owner, 10 Dec 2026: "too many font sizes"): seven sizes and three weights,
/// 400 regular, 500 medium (control labels, names), 600 semibold (titles, unread, emphasis).
/// Content stays 14 and 12, titles 26; nothing is smaller than 11.
enum TypeScale {
    /// A page or card's hero title: lecture, Updates, material, inspector, next plan.
    static var display: CGFloat { 26 }
    /// A topic header.
    static var heading: CGFloat { 20 }
    /// A plan title, conversation header, popover or sheet title.
    static var subheading: CGFloat { 16 }
    /// A plan's title in the Plans list.
    static var lecture: CGFloat { 15 }
    /// Content: rows, descriptions, messages.
    static var body: CGFloat { 14 }
    /// Sidebar rows, buttons, tabs, menu items, field text.
    static var control: CGFloat { 13 }
    /// Times, dates, counts, secondary lines.
    static var caption: CGFloat { 12 }
    /// Badge and avatar initials, unread digits.
    static var micro: CGFloat { 11 }
    /// Three-letter initials when two courses share their first letters; smaller so every letter fits the badge.
    static var badgeCollision: CGFloat { 9.5 }
}

/// SF Symbol sizes, kept apart from text sizes so the two stop mixing.
enum GlyphSize {
    /// An inline marker beside caption text, a disclosure chevron.
    static var micro: CGFloat { 11 }
    /// A glyph in a control or button.
    static var control: CGFloat { 13 }
    /// A source-list row's glyph.
    static var sidebar: CGFloat { 15 }
    /// The house is drawn larger than the glyphs beside it at the same size.
    static var sidebarHome: CGFloat { 14 }
    /// A list row's leading icon.
    static var row: CGFloat { 15 }
    /// An empty state's glyph.
    static var hero: CGFloat { 18 }
}

/// Interface text is 500, titles (15 and 17) 600, course text 400 (`body`).
/// `t11`, `t12` and `t13` sit on `TypeScale`; new text uses the names below them.
enum Type {
    static let t11: Font = .system(size: TypeScale.micro, weight: .medium)
    static let t12: Font = .system(size: TypeScale.caption, weight: .medium)
    static let t13: Font = control

    // The scale (`TypeScale`) as fonts.
    static let subheading: Font = .system(size: TypeScale.subheading, weight: .semibold)
    static let control: Font = .system(size: TypeScale.control, weight: .medium)
    static let caption: Font = .system(size: TypeScale.caption)
    static let captionEmphasis: Font = .system(size: TypeScale.caption, weight: .medium)
    /// Course text and messages: what people read rather than scan.
    static let body: Font = .system(size: 13)
    /// A screen's own title (Home's date, Upcoming, a course name).
    static let title: Font = .system(size: 22, weight: .bold)
    /// A list group's or page section's header, and the count after it (same size, regular).
    static let group: Font = .system(size: 15, weight: .semibold)
    static let groupCount: Font = .system(size: 15)

    /// Extra spacing that brings 13pt text to a 1.45 line height.
    static var bodyLineSpacing: CGFloat { 3 }
}

extension Color {
    static let stage = dynamic(light: 0xFFFFFF, dark: 0x191919)
    /// Round a page in the reader: a step off the paper in Light, so each page's edge shows with no shadow or line.
    static let readerStage = dynamic(light: 0xF5F5F4, dark: 0x191919)
    static let chrome = dynamic(light: 0xF3F3F3, dark: 0x222222)
    /// The outer frame: the rail and top bar, and the thin strip along the right and bottom.
    static let rail = dynamic(light: 0xEDEDEC, dark: 0x151516)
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
    static let sidebarSelected = dynamic(light: (0x000000, 0.075), dark: (0xFFFFFF, 0.10))
    static let sidebarHover = dynamic(light: (0x000000, 0.04), dark: (0xFFFFFF, 0.05))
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
    /// Text on `accentFill`.
    static let onAccent = Color.white
    /// A disabled primary button's fill and label: the native disabled look.
    static let disabledFill = Color(nsColor: .quaternaryLabelColor)
    static let disabledLabel = Color(nsColor: .tertiaryLabelColor)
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

    static let shadowPopup = dynamic(light: (0x000000, 0.12), dark: (0x000000, 0.40))

    static let success = dynamic(light: 0x1E7F3C, dark: 0x4CC26B)
    /// `success` on the reader's floating controls, deep enough for 3:1 on a pressed button over a black slide.
    static let readerChromeSuccess = dynamic(light: 0x187032, dark: 0x4CC26B)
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
    static let readerExpansion: Animation = .smooth(duration: 0.5)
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
    static let searchSlide: Animation = .timingCurve(0.4, 0, 0.2, 1, duration: 0.22)
    /// The search field easing in over that slide's end, so both are done together: it was opened to type in.
    static let searchReveal: Animation = .timingCurve(0.2, 0, 0, 1, duration: 0.15).delay(0.07)
    /// A small control appearing beside a field, with a hint of settle.
    static let pop: Animation = .spring(duration: 0.2, bounce: 0.1)
    /// A message just sent rising into its place, with a hint of settle.
    static let sent: Animation = .spring(duration: 0.25, bounce: 0.1)
    /// The same strong ease-out for the list gliding to a plan: long enough to show which way it went.
    static let glideSeconds: TimeInterval = 0.32
    static let glide: Animation = .timingCurve(0.23, 1, 0.32, 1, duration: glideSeconds)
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

    /// The same way in and out for what a hover shows or fills, where its flag is set without an animation of its own.
    func fadesOut(_ isShown: Bool) -> some View { motion(isShown ? nil : Motion.fast, value: isShown) }

    /// `.animation(_:value:)` that turns off under Reduce Motion.
    func motion<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
}
