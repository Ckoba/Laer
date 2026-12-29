import AppKit
import SwiftUI

struct NewUITokens: Equatable {
    let scheme: ColorScheme
    private let courseColorSlots: [Int: Int]

    /// Increase Contrast: hairlines and borders reach 3:1 and muted text steps up.
    let increaseContrast: Bool
    /// Reduce Transparency: see-through fills become solid.
    let reduceTransparency: Bool

    @MainActor init(
        scheme: ColorScheme, courseColorSlots: [Int: Int] = [:],
        increaseContrast: Bool = NewUIAccessibility.shared.increaseContrast,
        reduceTransparency: Bool = NewUIAccessibility.shared.reduceTransparency
    ) {
        self.scheme = scheme
        self.courseColorSlots = courseColorSlots
        self.increaseContrast = increaseContrast
        self.reduceTransparency = reduceTransparency
    }

    private var dark: Bool { scheme == .dark }
    /// The dark action pill's fill, and the ink on it (sign-in, the search palette, onboarding).
    var primaryFill: Color { dark ? Color(white: 0.94) : Color(white: 0.11) }
    var primaryInk: Color { dark ? .black : .white }
    // Home uses the stage’s --panel and scoped --card.
    var canvas: Color { dark ? color(0x1C1C1E) : color(0xFBFBFA) }
    var card: Color { dark ? color(0x28282B) : .white }
    var text: Color { dark ? color(0xF2F2F4) : color(0x1C1C1E) }
    var muted: Color {
        if increaseContrast { return dark ? color(0xD8D8DC) : color(0x3A3A3E) }
        return dark ? color(0xB8B8BC) : color(0x56565B)
    }
    /// A step behind `muted`, for what Laer says itself where nothing is: 4.5:1 on the canvas and on a card.
    var quiet: Color { increaseContrast ? muted : dark ? color(0x98989D) : color(0x6E6E73) }
    var cardMuted: Color { dark ? color(increaseContrast ? 0xE0E0E4 : 0xC9C9CD) : muted }
    var schoolLinkInk: Color { dark ? color(0x9CC2F5) : color(0x3064A0) }

    func fileKindColor(fileName: String, isFolder: Bool = false, isLink: Bool = false) -> Color {
        var kind = NewCourseFileKind(fileName: fileName, isFolder: isFolder, isLink: isLink)
        // A name with no extension is an unknown file, not a purple page, as its icon says.
        if kind == .page { kind = .other }
        return courseKindColor(kind)
    }
    var hairline: Color { increaseContrast ? contrastLine : ink.opacity(dark ? 0.07 : 0.06) }
    /// Under Increase Contrast every hairline and border reaches 3:1 on the canvas, cards and the popover.
    private var contrastLine: Color { ink.opacity(dark ? 0.42 : 0.46) }
    /// The schedule's hour lines and axis: a step stronger than `hairline`, so an hour can be followed
    /// across the week.
    var scheduleLine: Color { increaseContrast ? contrastLine : ink.opacity(dark ? 0.12 : 0.10) }
    var hover: Color { ink.opacity(dark ? 0.06 : 0.045) }
    var press: Color { ink.opacity(dark ? 0.10 : 0.08) }
    var tint: Color { ink.opacity(dark ? 0.07 : 0.05) }
    /// A flat switch: the track all segments share, faint enough that the chosen segment's fill on it stands clear.
    var switchTrack: Color { ink.opacity(dark ? 0.055 : 0.04) }
    var switchChosen: Color { ink.opacity(dark ? 0.12 : 0.085) }
    /// Keyboard focus is a hover-like fill and never outranks a selection: a focused row stays lighter than
    /// the selected one beside it (docs/ui-redesign.md, "No rings"; lead, 10 Dec 2026, over the mockup's 12%).
    var focus: Color { hover }
    /// The grey circle behind a notification from a person with no colour of their own.
    var notificationNeutralAvatar: Color { ink.opacity(0.12) }
    var selection: Color { text.opacity(0.08) } // --state-fill on expanded rows
    var focusedSelection: Color { text.opacity(0.14) }
    /// Laid over a `selection` pill, it gives `focusedSelection`.
    var selectionOnPill: Color { text.opacity(0.065) }
    /// Find highlights in the reader, the same in both appearances: the current match, then the rest.
    /// The document's dark text stays on top of both.
    var findMatch: Color { color(0xFFFF54) }
    var findCurrentMatch: Color { color(0xF19B4A) }
    /// The tint over the sign-in rows' material.
    var signInFill: Color { glassSolid.opacity(reduceTransparency ? 1 : dark ? 0.62 : 0.66) }
    /// What a see-through surface stands for when Reduce Transparency turns it solid.
    var glassSolid: Color { dark ? color(0x2C2C2E) : color(0xFAFAFA) }
    var glassHairline: Color { increaseContrast ? contrastLine : ink.opacity(dark ? 0.12 : 0.10) }
    /// The fill of `FloatingSurface`. At nine tenths, muted text keeps 4.5:1 over a white page and over black.
    var floatingFill: Color { (dark ? color(0x2A2A2D) : .white).opacity(reduceTransparency ? 1 : 0.9) }
    /// The same on the bell's panel, in the panel's own colour, so the bar isn't a dark strip on a lighter panel.
    var floatingPopoverFill: Color { notificationPopoverSurface.opacity(reduceTransparency ? 1 : 0.9) }
    /// Secondary text on rows of a floating panel that can be selected and pressed: there `muted` falls below 4.5:1.
    var floatingRowSecondary: Color { increaseContrast ? muted : dark ? color(0xD0D0D4) : color(0x4E4E53) }
    /// The rim round a highlight colour in the reader's tools. The dot keeps the colour it gives the page, which in Light
    /// is far below 3:1 on the bar, so the rim carries the contrast: a deeper tone of the same hue, a lighter blue in Dark.
    func markupSwatchRim(_ ink: ReaderMark.Ink) -> Color {
        switch ink {
        case .yellow: color(dark ? 0xFFD60A : 0x7D6000)
        case .green: color(dark ? 0x30D158 : 0x187032)
        case .blue: color(dark ? 0x7AADFF : 0x0B5FCC)
        }
    }

    var paletteScrim: Color { dark ? .black.opacity(0.44) : color(0x141416).opacity(0.20) }
    /// The highlighted result; the field always has focus, so there is no unfocused state.
    var paletteSelection: Color { text.opacity(dark ? 0.11 : 0.085) }
    var paletteMark: Color { text.opacity(dark ? 0.14 : 0.08) }
    var notificationEmptyIcon: Color { dark ? color(0xA1A1A8) : muted }
    func notificationSearchPlaceholder(inPopover: Bool) -> Color {
        dark && inPopover ? color(increaseContrast ? 0xEAEAEE : 0xD6D6DB) : muted
    }

    var notificationSearchSeparator: Color { dark && !increaseContrast ? ink.opacity(0.20) : glassHairline }

    /// The filter bar's unselected icons. The dark popover is lighter than Home, so they take its rows'
    /// stronger ink there.
    func notificationBarIcon(inPopover: Bool) -> Color {
        dark && inPopover ? notificationRowSecondary(inPopover: true) : muted
    }

    var now: Color { dark ? color(0xE0443B) : color(0xD72C20) }
    var nowOverEvent: Color { dark ? color(0xFF8A80) : now }
    var bellBadgeInk: Color { dark ? color(0x161617) : canvas }
    var today: Color { dark ? color(0xD1342B) : color(0xC92C23) }
    func notificationRowFill(expanded: Bool, focused: Bool, hovered: Bool, inPopover: Bool = false) -> Color {
        if dark && inPopover {
            // The dark popover's surface is already a light grey, so row states darken it instead: the one overdue
            // red keeps 4.5:1 under every fill, and the expanded (selected) row stays the strongest.
            if expanded { return .black.opacity(focused ? 0.18 : 0.12) }
            return focused || hovered ? .black.opacity(0.06) : .clear
        }
        if expanded { return text.opacity(focused ? 0.17 : 0.08) }
        // Focus is hover-like, so an expanded (selected) row always stays the strongest fill.
        return focused || hovered ? text.opacity(0.05) : .clear
    }

    var notificationPopoverSurface: Color { dark ? color(0x3E3E41) : Color(white: 0.98) }

    func notificationRowSecondary(inPopover: Bool) -> Color {
        guard inPopover else { return muted }
        return dark ? Color(white: 0.88) : Color(white: 0.285)
    }

    var notificationPersonInitialsInk: Color { dark ? .white : text }

    func notificationRowPress(expanded: Bool, focused: Bool, hovered: Bool, inPopover: Bool) -> Color {
        guard dark else {
            // The focused, expanded row fill already darkens the surface behind the timestamp and the overdue red.
            return expanded && focused ? .black.opacity(0.02) : press
        }
        if expanded { return .black.opacity(0.08) }

        let environment = EnvironmentValues()
        let base = (inPopover ? notificationPopoverSurface : canvas).resolve(in: environment)
        let fill = notificationRowFill(expanded: false, focused: focused, hovered: hovered, inPopover: inPopover)
            .resolve(in: environment)

        // The mockup subtracts 7.65 from each sRGB channel of the row fill.
        func pressedChannel(_ base: Float, _ overlay: Float) -> Float {
            base * (1 - fill.opacity) + overlay * fill.opacity - 0.03
        }
        return Color(Color.Resolved(red: pressedChannel(base.red, fill.red),
                                    green: pressedChannel(base.green, fill.green),
                                    blue: pressedChannel(base.blue, fill.blue)))
    }

    func notificationFilterFill(selected: Bool, focused: Bool, pressed: Bool) -> Color {
        // The course tabs' selected fill, a step deeper with focus.
        if selected { return focused ? focusedSelection : selection }
        if pressed && !dark { return press }
        // Focus is the filter's own hover, never a raised pill (docs/ui-redesign.md).
        if focused { return hover }
        return pressed ? press : .clear
    }

    func notificationFilterInk(selected: Bool, focused: Bool, hovered: Bool) -> Color {
        selected || focused || (dark && hovered) ? text : muted
    }

    func notificationSearchClearFill(focused: Bool, inPopover: Bool) -> Color {
        guard dark else { return muted }
        if inPopover { return focused ? text : notificationBarIcon(inPopover: true) }
        return color(focused ? 0xBDBDC2 : 0xA1A1A8)
    }

    struct FocusAppearance {
        let ink: Color
        let fill: Color
        let pressedFill: Color

        /// A button on a solid fill: its own ink lightens a little, more when pressed.
        init(onSolid ink: Color) {
            self.init(ink: ink, fill: ink.opacity(0.18), pressedFill: ink.opacity(0.24))
        }

        init(ink: Color, fill: Color, pressedFill: Color) {
            self.ink = ink
            self.fill = fill
            self.pressedFill = pressedFill
        }
    }

    func notificationActionFocus(inPopover: Bool) -> FocusAppearance {
        if dark && inPopover {
            // The row and capsule also lighten the popover surface.
            return .init(ink: .white, fill: .white.opacity(0.065), pressedFill: .white.opacity(0.08))
        }
        return .init(ink: text, fill: focus, pressedFill: press)
    }

    var courseInk: Color { dark ? color(0xD1D1D3) : color(0x48484A) }

    private var ink: Color { dark ? .white : .black }

    static var spacing: CGFloat { 16 }
    static var inset: CGFloat { 24 }
    /// A screen's one raised card (`Radius.card`).
    static var lectureRadius: CGFloat { Radius.card }
    static var lectureHeight: CGFloat { 300 }
    static var proseMeasure: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: nativeFont(.content)]).width * 68
    }
    static var notificationRadius: CGFloat { 18 }
    static var controlRadius: CGFloat { Radius.m }

    /// The top of a card's edge: in dark a faint light rim, which Increase Contrast turns into the 3:1 hairline.
    var cardTopEdge: Color { dark && !increaseContrast ? .white.opacity(0.08) : hairline }

    /// A crisp card: its hairline draws the edge and two small shadows lift it a little off the page. In Dark the lighter
    /// surface does the lifting.
    func cardBackground(radius: CGFloat, compact: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(card)
            .shadow(color: .black.opacity(dark ? 0.24 : 0.045), radius: compact ? 6 : 10, y: compact ? 3 : 4)
            .shadow(color: .black.opacity(dark ? 0.20 : 0.04), radius: 1, y: 1)
            .overlay { shape.strokeBorder(cardEdge, lineWidth: 0.5) }
    }

    /// Round a card: a step stronger than `hairline`, as white on the light canvas needs it.
    var cardEdge: Color { increaseContrast ? contrastLine : ink.opacity(dark ? 0.10 : 0.12) }

    func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16 & 255) / 255,
              green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    struct CourseColors {
        let hue: Color
        let tint: Color
    }

    var coursePalette: [CourseColors] {
        // --course-UM/PT/QM/CP and the sRGB equivalents of their --course-square colors.
        let swatches: [(UInt32, UInt32)] = dark
            ? [(0x6FA0FF, 0x2D384D), (0xAA8CF2, 0x3A344B), (0x4CC4B8, 0x1D3F3B), (0xE5A53D, 0x443520)]
            : [(0x2F6BD9, 0xD5E2F9), (0x7650CC, 0xE2DDF7), (0x0A7068, 0xC8E9E5), (0x9A6000, 0xF1DEC9)]
        return swatches.map { CourseColors(hue: color($0.0), tint: color($0.1)) }
    }

    /// People's circles: the courses' hues and three more, as with four most of a class shared one (design council, 28 Dec
    /// 2026). No red, which marks now and overdue.
    var personPalette: [CourseColors] {
        let more: [(UInt32, UInt32)] = dark
            ? [(0xF08CC0, 0x4A2D3C), (0x93C56B, 0x2C3D22), (0xA9B4C4, 0x353B44)]
            : [(0xB0387F, 0xF7DCEB), (0x3B7A22, 0xDDEBCF), (0x5B6472, 0xE2E5EA)]
        return coursePalette + more.map { CourseColors(hue: color($0.0), tint: color($0.1)) }
    }

    func courseColors(for courseID: Int) -> CourseColors {
        courseSwatch(at: courseColorSlots[courseID] ?? courseID)
    }

    func courseSwatch(at index: Int) -> CourseColors {
        let palette = coursePalette
        return palette[Int(index.magnitude % UInt(palette.count))]
    }

    /// The course's soft square behind its initials in the sidebar (owner, 8 Dec 2026: the mocks' tint, not a solid hue).
    func sidebarCourseBadgeFill(for courseID: Int) -> Color {
        courseColors(for: courseID).tint
    }

    /// Initials in the course hue, taken 15% toward black (light) or white (dark) so they pass 4.5:1 on the tint.
    func sidebarCourseBadgeInk(for courseID: Int) -> Color {
        badgeInk(courseColors(for: courseID).hue)
    }

    func badgeInk(_ hue: Color) -> Color {
        let hue = NSColor(hue)
        return Color(nsColor: hue.blended(withFraction: 0.15, of: dark ? .white : .black) ?? hue)
    }

    enum SidebarDestination: CaseIterable {
        case home, calendar, messages
    }

    /// Distinct glyph hues for Home, Calendar and Messages (owner, 8 Dec 2026); labels stay neutral.
    /// Search and Archived have no hue of their own.
    func sidebarDestinationColor(_ destination: SidebarDestination) -> Color {
        switch destination {
        case .home: color(dark ? 0x73B8F2 : 0x1A66A3)
        case .calendar: color(dark ? 0xE8AE64 : 0x8F5106)
        case .messages: color(dark ? 0x7ACA90 : 0x236E3D)
        }
    }

    enum EventState: CaseIterable {
        case upcoming, past, selected
    }

    func eventHairline(_ state: EventState) -> Color {
        guard dark, !increaseContrast else { return hairline }
        return ink.opacity(state == .selected ? 0.10 : 0.06)
    }

    func eventSecondary(_ state: EventState) -> Color {
        switch state {
        // Clear of the title's ink, and still 4.5:1 on the lighter fill under the keyboard's.
        case .selected: dark ? color(increaseContrast ? 0xE5E5E9 : 0xCDCDD1) : muted
        case .upcoming, .past: muted
        }
    }

    /// An event's name: a step quieter once it is over, but still ahead of its time and room.
    func eventTitle(_ state: EventState) -> Color {
        guard state == .past, !increaseContrast else { return text }
        return dark ? color(0xD5D5D8) : color(0x39393D)
    }

    var eventFocus: Color { text.opacity(0.08) }

    func eventPress(_ state: EventState) -> Color {
        state == .selected ? .black.opacity(0.08) : press
    }

    /// The owner's ladder on the one type scale (`TypeScale`). `title`, `content`, `secondary` and `menu`
    /// are the original names and stay as aliases.
    struct TextSize: Equatable, Sendable {
        let rawValue: CGFloat

        static let display = TextSize(rawValue: TypeScale.display)
        static let heading = TextSize(rawValue: TypeScale.heading)
        static let subheading = TextSize(rawValue: TypeScale.subheading)
        static let body = TextSize(rawValue: TypeScale.body)
        static let control = TextSize(rawValue: TypeScale.control)
        static let caption = TextSize(rawValue: TypeScale.caption)
        static let micro = TextSize(rawValue: TypeScale.micro)

        static let title = display
        static let content = body
        static let secondary = caption
        static let menu = control
    }

    static func font(_ size: TextSize, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size.rawValue, weight: weight)
    }

    static func nativeFont(_ size: TextSize) -> NSFont {
        .systemFont(ofSize: size.rawValue)
    }
}

extension AppModel {
    func newUITokens(scheme: ColorScheme) -> NewUITokens {
        NewUITokens(scheme: scheme, courseColorSlots: account?.courses.colorSlots ?? [:])
    }
}

struct NewHomeButton<Label: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.newHomePressInput) private var pressInput
    @Environment(\.newHomeKeyboardFillSuppressed) private var fillSuppressed
    @State private var hovered = false
    @State private var pressPulse: UUID?

    var selected = false
    /// The selected fill is drawn by the control's shared, sliding pill (`segmentPill`), so the
    /// button adds only the focused or pressed deepening on top of it.
    var selectionIsPill = false
    var keyboardFocused = false
    /// The control has a shape of its own at rest (a filled button, a calendar chip), so the pointer adds no
    /// fill: only the press and the keyboard focus do. A segment under a sliding pill and a calendar event
    /// (`eventState`) count as shaped without saying so.
    var shaped = false
    var eventState: NewUITokens.EventState?
    var radius = NewUITokens.controlRadius
    var focusAppearance: NewUITokens.FocusAppearance?
    var itemFocus: (binding: FocusState<String?>.Binding, id: String)?
    /// Takes the keyboard whatever the Mac's Keyboard navigation setting, as a schedule's events do.
    var takesKeyboard = false
    var clearsHoverOnAction = false
    var pressScale: CGFloat = 1
    var hoverFill: Color?
    var pressFill: Color?
    var chromeInset: CGFloat = 0
    var role: ButtonRole?
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Group {
            if let itemFocus, eventState != nil || takesKeyboard {
                button
                    .focusable()
                    .focusEffectDisabled()
                    .focused(itemFocus.binding, equals: itemFocus.id)
            } else if let itemFocus {
                button.focused(itemFocus.binding, equals: itemFocus.id)
            } else {
                button
            }
        }
        .highlightOnHover { hovered = $0 }
        .task(id: pressPulse) { [pressPulse] in
            guard pressPulse != nil else { return }
            if let pressInput {
                await pressInput.pause(Self.minimumPress)
            } else {
                try? await Task.sleep(for: Self.minimumPress)
            }
            guard !Task.isCancelled, self.pressPulse == pressPulse else { return }
            self.pressPulse = nil
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static var minimumPress: Duration { .milliseconds(100) }

    private var button: some View {
        Button(role: role, action: {
            let pointer = pressInput?.isPointer() ?? NewHomeInput.isPointer
            // A light tap has no held press, so a pointer click shows the press fill for a moment.
            // Reduce Motion keeps the fill and drops only the scale and its animation.
            if pointer { pressPulse = UUID() }
            if clearsHoverOnAction { NewHomeInput.animate(nil) { hovered = false } }
            action()
        }, label: label)
            .buttonStyle(Style(
                tokens: NewUITokens(scheme: scheme), selected: selected, focused: keyboardFocused, tracksFocus: itemFocus == nil, fillSuppressed: fillSuppressed,
                hovered: hovered, radius: radius, eventState: eventState, focusAppearance: focusAppearance,
                pulsing: pressPulse != nil, pressScale: pressScale, hoverFill: hoverFill, pressFill: pressFill,
                chromeInset: chromeInset, selectionIsPill: selectionIsPill,
                hasRestShape: shaped || selectionIsPill || eventState != nil
            ))
            .focusEffectDisabled()
    }

    private struct Style: ButtonStyle {
        let tokens: NewUITokens
        let selected: Bool
        let focused: Bool
        let tracksFocus: Bool
        let fillSuppressed: Bool
        let hovered: Bool
        let radius: CGFloat
        let eventState: NewUITokens.EventState?

        let focusAppearance: NewUITokens.FocusAppearance?
        let pulsing: Bool
        let pressScale: CGFloat
        let hoverFill: Color?
        let pressFill: Color?
        let chromeInset: CGFloat
        let selectionIsPill: Bool
        let hasRestShape: Bool

        func makeBody(configuration: Configuration) -> some View { Chrome(style: self, configuration: configuration) }
    }

    /// Reads the keyboard's focus from where the button is. A focus state of its own for every button made SwiftUI gather
    /// them all again, for the whole window, at each step of a resize.
    private struct Chrome: View {
        private let focus = OwnKeyboardFocus()
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.newHomePressInput) private var pressInput
        @State private var heldByPointer = false
        let style: Style
        let configuration: ButtonStyleConfiguration

        init(style: Style, configuration: ButtonStyleConfiguration) {
            self.style = style
            self.configuration = configuration
        }

        private var focused: Bool { (style.focused || (style.tracksFocus && focus.isOn)) && !style.fillSuppressed }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
            let reduced = pressInput?.reduceMotion ?? reduceMotion
            let pressed = style.pulsing || (isEnabled && heldByPointer)
            let label = configuration.label
                .background { shape.inset(by: style.chromeInset).fill(fill(pressed: pressed)) }
                .scaleEffect(pressed && !reduced ? style.pressScale : 1)
                .animation(reduced ? nil : Motion.press, value: pressed)
                // A fill that reaches past the label takes the click there too; one drawn inside it keeps the larger target.
                .contentShape(shape.inset(by: min(style.chromeInset, 0)))
                .onChange(of: configuration.isPressed) { _, down in
                    heldByPointer = down && (pressInput?.isPointer() ?? NewHomeInput.isPointer)
                }
            if focused, let focusAppearance = style.focusAppearance {
                label.foregroundStyle(focusAppearance.ink)
            } else {
                label
            }
        }

        private func fill(pressed: Bool) -> Color {
            let tokens = style.tokens
            if style.selected && style.selectionIsPill { return focused || pressed ? tokens.selectionOnPill : .clear }
            if style.selected { return focused || pressed ? tokens.focusedSelection : tokens.selection }
            if focused, let focusAppearance = style.focusAppearance {
                return pressed ? focusAppearance.pressedFill : focusAppearance.fill
            }
            if pressed { return style.pressFill ?? style.eventState.map(tokens.eventPress) ?? tokens.press }
            if focused { return style.eventState == nil ? tokens.focus : tokens.eventFocus }
            return isEnabled && style.hovered && !style.hasRestShape ? (style.hoverFill ?? tokens.hover) : .clear
        }
    }
}

/// Whether the keyboard is on this control itself. SwiftUI's own value is that of the nearest thing around it that takes
/// the keyboard. In a list that is one stop for Tab, that is the list, so every row would say it has the keyboard, unless
/// the Mac's Keyboard navigation setting makes each button a stop of its own.
struct OwnKeyboardFocus: DynamicProperty {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isInKeyboardList) private var isInKeyboardList

    @MainActor var isOn: Bool { isFocused && (!isInKeyboardList || NSApp.isFullKeyboardAccessEnabled) }
}

extension View {
    /// Makes a list one stop for the keyboard. The list says which row it is on; `OwnKeyboardFocus` says no for the rest.
    func keyboardList() -> some View {
        environment(\.isInKeyboardList, true)
            .focusable()
            .focusEffectDisabled()
    }
}

/// Placed in the background of a button's label or of something focusable, says whether that has the keyboard; made
/// focusable itself, it is not told. For a control that a list has many of: SwiftUI gathers every `@FocusState` in the window
/// again whenever the list or the window is laid out.
struct KeyboardFocusWatch: View {
    private var focus = OwnKeyboardFocus()
    @Binding var isFocused: Bool

    init(isFocused: Binding<Bool>) { _isFocused = isFocused }

    var body: some View {
        let hasFocus = focus.isOn
        Color.clear.onChange(of: hasFocus, initial: true) { if isFocused != hasFocus { isFocused = hasFocus } }
    }
}

struct NewHomeIcon: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    let title: String
    var selected = false
    var rotateValue = 0
    let action: () -> Void

    var body: some View {
        NewHomeButton(selected: selected, pressScale: 0.97, action: action) {
            Image(systemName: symbol)
                .symbolRotateEffect(value: rotateValue, reduceMotion: reduceMotion)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 28)
                .opacity(enabled ? 1 : 0.4)
        }
        .accessibilityLabel(title)
        .help(title)
    }
}

struct NewHomePressInput {
    let isPointer: @MainActor () -> Bool
    let reduceMotion: Bool
    let pause: @MainActor (Duration) async -> Void
}

extension EnvironmentValues {
    @Entry var newHomePressInput: NewHomePressInput?
    /// Set by `keyboardList()`.
    @Entry var isInKeyboardList = false
    /// The notification search field is the real first responder. SwiftUI's focus state can still name another
    /// view then (the list, an event), so nothing shows Home's keyboard-focus fill until the field lets go.
    @Entry var newHomeKeyboardFillSuppressed = false
}
