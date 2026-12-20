import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewUITokenContrastTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func homeColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let controlStates: [(String, Color)] = [
            ("rest", .clear), ("hover", tokens.hover), ("press", tokens.press),
            ("focus", tokens.focus), ("selected", tokens.selection),
            ("focused selection", tokens.focusedSelection)
        ]
        let surfaces: [(String, Color, Color)] = [
            ("canvas", tokens.canvas, tokens.muted),
            ("card", tokens.card, tokens.cardMuted)
        ]

        for (name, surface, secondary) in surfaces {
            let base = try SRGB(surface)
            for (state, fill) in controlStates {
                let background = try SRGB(fill).over(base)
                try check(tokens.text, on: background, minimum: 4.5, "Text on \(name), \(state)")
                try check(secondary, on: background, minimum: 4.5, "Secondary text on \(name), \(state)")
            }

            let glass = try SRGB(tokens.tint).over(SRGB(tokens.glass).over(base))
            for (state, fill) in controlStates {
                let background = try SRGB(fill).over(glass)
                try check(tokens.text, on: background, minimum: 4.5, "Text on glass over \(name), \(state)")
            }
        }

        if scheme == .dark {
            try check(tokens.cardMuted, on: SRGB(tokens.card), minimum: 7, "Secondary text on dark card")
        }

        try check(.white, on: SRGB(tokens.today), minimum: 4.5, "Today’s date")
        try check(tokens.now, on: SRGB(tokens.canvas), minimum: 3, "Now on canvas")

        for state in NewUITokens.EventState.allCases {
            let surface = try SRGB(tokens.eventBackground(state))
            let secondary = tokens.eventSecondary(state)
            let fills: [(String, Color)] = [
                ("rest", .clear), ("hover", tokens.eventHover),
                ("press", tokens.eventPress(state)), ("focus", tokens.eventFocus)
            ]
            for (name, fill) in fills {
                let background = try SRGB(fill).over(surface)
                try check(tokens.text, on: background, minimum: 4.5, "Event title, \(state), \(name)")
                try check(secondary, on: background, minimum: 4.5, "Event details, \(state), \(name)")
                try check(tokens.nowOverEvent, on: background, minimum: 3, "Now across an event, \(state), \(name)")
                for (index, course) in tokens.coursePalette.enumerated() {
                    let stripe = try SRGB(tokens.eventStripeOverlay(state)).over(SRGB(course.hue))
                    check(stripe, on: background, minimum: 3, "Course stripe \(index + 1), \(state), \(name)")
                }
            }
        }
        for (index, course) in tokens.coursePalette.enumerated() {
            try check(course.hue, on: SRGB(tokens.canvas), minimum: 3, "Course hue \(index + 1) on canvas")
            try check(tokens.courseInk, on: SRGB(course.tint), minimum: 4.5, "Course badge initials \(index + 1)")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func sidebarCourseBadgesMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let rail = try SRGB(Color(Color.rail.resolve(in: environment)))
        let rowFills: [Color] = [.clear, .sidebarHover, .sidebarSelected, .pressed]
        for index in tokens.coursePalette.indices {
            // The tint square is decoration; the initials carry the course on every row state.
            let fill = try SRGB(tokens.sidebarCourseBadgeFill(for: index))
            try check(tokens.sidebarCourseBadgeInk(for: index), on: fill, minimum: 4.5, "Sidebar badge text for hue \(index)")
            for rowFill in rowFills {
                let surface = try SRGB(Color(rowFill.resolve(in: environment))).over(rail)
                try check(tokens.sidebarCourseBadgeInk(for: index), on: surface, minimum: 3, "Sidebar badge text on row for hue \(index)")
            }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func sidebarDestinationColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let rail = try SRGB(Color(Color.rail.resolve(in: environment)))
        let rowFills: [(String, Color)] = [
            ("rest", .clear), ("hover", .sidebarHover), ("selected", .sidebarSelected), ("pressed", .pressed)
        ]
        for destination in NewUITokens.SidebarDestination.allCases {
            let ink = tokens.sidebarDestinationColor(destination)
            for (state, rowFill) in rowFills {
                let surface = try SRGB(Color(rowFill.resolve(in: environment))).over(rail)
                try check(ink, on: surface, minimum: 3, "Sidebar \(destination) icon on \(state)")
            }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func fileKindColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let stage = try SRGB(Color(Color.stage.resolve(in: environment)))
        let received = try SRGB(tokens.receivedBubble).over(SRGB(tokens.canvas))
        let surfaces: [(String, SRGB)] = [
            ("canvas", try SRGB(tokens.canvas)),
            ("card", try SRGB(tokens.card)),
            ("updatesPost", try SRGB(tokens.updatesPost)),
            ("receivedBubble", received),
            ("stage", stage)
        ]
        let kinds: [(String, NewCourseFileKind)] = [
            ("folder", .folder), ("link", .link), ("slides", .slides), ("sheet", .sheet),
            ("video", .video), ("pdf", .pdf), ("document", .document), ("page", .page), ("other", .other)
        ]
        for (surfaceName, background) in surfaces {
            for (kindName, kind) in kinds {
                try check(tokens.courseKindColor(kind), on: background, minimum: 3,
                          "File kind \(kindName) on \(surfaceName)")
            }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func calendarStatusColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let success = Color(Color.success.resolve(in: environment))
        let canvas = try SRGB(tokens.canvas)
        let surfaces: [(String, SRGB)] = [
            ("canvas", canvas),
            ("card", try SRGB(tokens.card)),
            ("upcoming chip", try SRGB(tokens.eventBackground(.upcoming))),
            ("selected canvas", try SRGB(tokens.selection).over(canvas))
        ]
        for (name, surface) in surfaces {
            try check(tokens.courseOverdue, on: surface, minimum: 4.5, "Overdue text on \(name)")
            try check(success, on: surface, minimum: 3, "Completed tick on \(name)")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func settingsColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let colors = SettingsColors(scheme: scheme)
        let card = try SRGB(colors.card)
        let button = try SRGB(colors.button)
        let sent = try SRGB(colors.ui.sentBubble)
        try check(colors.ui.sentBubble, on: card, minimum: 3, "Settings on-switch track on card")
        try check(colors.ui.sentInk, on: sent, minimum: 4.5, "Settings on-switch knob on track")
        let briefs = try SRGB(colors.briefsTile)
        try check(.white, on: briefs, minimum: 4.5, "Settings briefs tile glyph")
        try check(colors.briefsTile, on: card, minimum: 3, "Settings briefs tile on card")
        try check(colors.ui.courseKindColor(.folder), on: card, minimum: 3, "Settings Finder folder on card")
        try check(colors.ui.courseOverdue, on: card, minimum: 3, "Settings error icon on card")
        try check(colors.ui.courseOverdue, on: button, minimum: 4.5, "Settings destructive button label")
        for seed in colors.ui.coursePalette.indices {
            let avatar = colors.ui.messageAvatar(for: seed)
            let fill = try SRGB(avatar.fill)
            try check(avatar.fill, on: card, minimum: 3, "Settings account circle \(seed) on card")
            try check(avatar.ink, on: fill, minimum: 4.5, "Settings account initials \(seed)")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func notificationsUpdatesAndMessagesColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let success = Color(Color.success.resolve(in: environment))
        let canvas = try SRGB(tokens.canvas)
        let popover = try SRGB(tokens.notificationPopoverSurface)
        let updatesPost = try SRGB(tokens.updatesPost)
        // Messages and Updates sit on the same canvas as Home.
        let glass = try SRGB(tokens.glass).over(canvas)
        let selectedGlass = try SRGB(tokens.selection).over(glass)
        let messageTint = try SRGB(tokens.tint).over(canvas)

        try check(tokens.unreadFilterBlue, on: glass, minimum: 3, "Messages unread filter icon on glass")
        try check(tokens.unreadFilterBlue, on: selectedGlass, minimum: 3, "Messages unread filter icon on selected glass")
        try check(tokens.courseKindColor(.slides), on: canvas, minimum: 3, "Messages amber star on canvas")
        try check(tokens.courseOverdue, on: messageTint, minimum: 4.5, "Messages destructive Delete label")
        // An overdue deadline in the bell, in the one overdue red, at rest and under every row fill, pressed or not,
        // in Home's list and the popover.
        for (inPopover, surface) in [(false, canvas), (true, popover)] {
            for (expanded, focused, hovered) in [(false, false, false), (false, false, true), (true, false, false),
                                                 (false, true, false), (true, true, false)] {
                let row = try SRGB(tokens.notificationRowFill(
                    expanded: expanded, focused: focused, hovered: hovered, inPopover: inPopover
                )).over(surface)
                let press = try SRGB(tokens.notificationRowPress(
                    expanded: expanded, focused: focused, hovered: hovered, inPopover: inPopover
                ))
                for (pressed, background) in [(false, row), (true, press.over(row))] {
                    try check(tokens.courseOverdue, on: background, minimum: 4.5,
                              "Notification overdue line, popover \(inPopover), expanded \(expanded), focused \(focused), hovered \(hovered), pressed \(pressed)")
                }
            }
        }
        try check(success, on: canvas, minimum: 3, "Notifications cleared icon on canvas")
        try check(success, on: popover, minimum: 3, "Notifications cleared icon in popover")
        for (index, course) in tokens.coursePalette.enumerated() {
            try check(course.hue, on: updatesPost, minimum: 3, "Pinned update pin \(index + 1) on post")
            let avatar = tokens.messageAvatar(for: index)
            let fill = try SRGB(avatar.fill)
            try check(avatar.ink, on: fill, minimum: 4.5, "Person notification initials \(index + 1)")
            try check(avatar.fill, on: canvas, minimum: 3, "Person notification circle \(index + 1) on canvas")
            try check(avatar.fill, on: popover, minimum: 3, "Person notification circle \(index + 1) in popover")
        }
    }

    /// Increase Contrast: every hairline and border reaches 3:1 on the surfaces it is drawn over, and muted text steps
    /// up from its standard contrast while keeping 4.5:1 (lead, 10 Dec 2026).
    @Test(arguments: [ColorScheme.light, .dark])
    func increaseContrastLiftsLinesToThreeToOneAndMutedText(scheme: ColorScheme) throws {
        let standard = NewUITokens(scheme: scheme, increaseContrast: false, reduceTransparency: false)
        let tokens = NewUITokens(scheme: scheme, increaseContrast: true, reduceTransparency: false)
        let surfaces = [("canvas", tokens.canvas), ("card", tokens.card), ("popover", tokens.notificationPopoverSurface),
                        ("post", tokens.updatesPost), ("updates", tokens.updatesCanvas), ("glass", tokens.glassSolid)]
        for (name, surface) in surfaces {
            let background = try SRGB(surface)
            for (role, line) in [("hairline", tokens.hairline), ("schedule line", tokens.scheduleLine),
                                 ("glass hairline", tokens.glassHairline),
                                 ("search separator", tokens.notificationSearchSeparator),
                                 ("card top edge", tokens.cardTopEdge),
                                 ("event hairline", tokens.eventHairline(.upcoming)),
                                 ("selected event hairline", tokens.eventHairline(.selected))] {
                try check(line, on: background, minimum: 3, "Increase Contrast \(role) on \(name)")
            }
            let muted = try SRGB(tokens.muted).over(background).contrast(with: background)
            let before = try SRGB(standard.muted).over(background).contrast(with: background)
            #expect(muted > before && muted >= 4.5, "Increase Contrast muted text on \(name): \(muted):1, was \(before):1")
        }
        // The popover's search placeholder steps up with the muted text.
        let popover = try SRGB(tokens.notificationPopoverSurface)
        let placeholder = try SRGB(tokens.notificationSearchPlaceholder(inPopover: true)).over(popover).contrast(with: popover)
        let placeholderBefore = try SRGB(standard.notificationSearchPlaceholder(inPopover: true)).over(popover).contrast(with: popover)
        #expect(placeholder > placeholderBefore, "Increase Contrast popover placeholder: \(placeholder):1, was \(placeholderBefore):1")
    }

    /// Reduce Transparency: the glass tints become the solid surface they stand for.
    @Test(arguments: [ColorScheme.light, .dark])
    func reduceTransparencyMakesGlassSolid(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme, increaseContrast: false, reduceTransparency: true)
        for (role, tint) in [("glass", tokens.glass), ("panel tint", tokens.glassPanelTint), ("palette", tokens.paletteGlass)] {
            #expect(try SRGB(tint).alpha == 1, "Reduce Transparency \(role) is solid")
        }
    }

    /// Focus never outranks the selection (docs/ui-redesign.md): over the same surface a focused row is no
    /// darker in light, or lighter in dark, than a resting selected one.
    @Test(arguments: [ColorScheme.light, .dark])
    func keyboardFocusStaysBelowTheSelection(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        for (inPopover, surface) in [(false, try SRGB(tokens.canvas)), (true, try SRGB(tokens.notificationPopoverSurface))] {
            let surfaceName = inPopover ? "popover" : "canvas"
            let selected = try SRGB(tokens.selection).over(surface).contrast(with: surface)
            let focused = try SRGB(tokens.focus).over(surface).contrast(with: surface)
            #expect(focused < selected, "List focus vs selection on \(surfaceName)")
            // The bell's filter pills follow the same rule: a focused filter reads as hovered, below the chosen one.
            let selectedFilter = try SRGB(tokens.notificationFilterFill(selected: true, focused: false, pressed: false, hovered: false))
                .over(surface).contrast(with: surface)
            let focusedFilter = try SRGB(tokens.notificationFilterFill(selected: false, focused: true, pressed: false, hovered: false))
                .over(surface).contrast(with: surface)
            let hoveredFilter = try SRGB(tokens.notificationFilterFill(selected: false, focused: false, pressed: false, hovered: true))
                .over(surface).contrast(with: surface)
            // Light's chosen filter is a raised white pill, lighter than the bar while hover darkens it, so the
            // two are compared only in dark, where both lighten.
            if scheme == .dark { #expect(focusedFilter < selectedFilter, "Filter focus vs selection on \(surfaceName)") }
            #expect(focusedFilter == hoveredFilter, "Filter focus reads as hover on \(surfaceName)")
            let expanded = try SRGB(tokens.notificationRowFill(expanded: true, focused: false, hovered: false, inPopover: inPopover))
                .over(surface).contrast(with: surface)
            let focusedRow = try SRGB(tokens.notificationRowFill(expanded: false, focused: true, hovered: false, inPopover: inPopover))
                .over(surface).contrast(with: surface)
            #expect(focusedRow < expanded, "Bell focus vs expanded row on \(surfaceName)")
        }
    }

    private func check(_ ink: Color, on background: SRGB, minimum: Double, _ role: String) throws {
        try check(SRGB(ink).over(background), on: background, minimum: minimum, role)
    }

    private func check(_ ink: SRGB, on background: SRGB, minimum: Double, _ role: String) {
        let contrast = ink.contrast(with: background)
        #expect(contrast >= minimum, "\(role) has \(contrast):1 contrast, needs \(minimum):1")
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
            SRGB(channels: zip(channels, background.channels).map { foreground, background in
                foreground * alpha + background * (1 - alpha)
            })
        }

        func contrast(with other: SRGB) -> Double {
            let first = luminance
            let second = other.luminance
            return (max(first, second) + 0.05) / (min(first, second) + 0.05)
        }

        private var luminance: Double {
            let linear = channels.map { value in
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
    }
}
