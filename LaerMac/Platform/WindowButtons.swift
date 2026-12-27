import AppKit
import QuartzCore
import SwiftUI

/// Keeps the window buttons pinned to the top bar's row on every screen. Switching screens updates
/// `NSWindow.title` via `.navigationTitle` (and updates scene/toolbar state), which causes AppKit
/// to re-tile the titlebar and reset the buttons ~4pt higher. Correcting their origins synchronously
/// (`queue: nil`) with implicit Core Animation actions disabled puts them back inside the same
/// layout pass before the frame commits, so they never visibly jump.
struct WindowButtonWatch: NSViewRepresentable {
    var firstButtonCenterX: CGFloat
    var centerY: CGFloat
    /// Off while the title bar is the system's (focus mode), so the buttons stay where AppKit puts them.
    var aligns = true

    func makeNSView(context: Context) -> WatchView {
        let view = WatchView()
        configure(view)
        return view
    }

    func updateNSView(_ view: WatchView, context: Context) {
        configure(view)
        view.align()
    }

    private func configure(_ view: WatchView) {
        view.firstButtonCenterX = firstButtonCenterX
        view.centerY = centerY
        view.aligns = aligns
    }

    static func dismantleNSView(_ view: WatchView, coordinator: ()) { view.stop() }

    final class WatchView: NSView {
        private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        var firstButtonCenterX: CGFloat = 0
        var centerY: CGFloat = 0
        var aligns = true
        private var observers: [NSObjectProtocol] = []
        private var titleObservation: NSKeyValueObservation?
        private weak var watchedContainer: NSView?
        private var isAligning = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
            align()
            DispatchQueue.main.async { [weak self] in self?.align() }
        }

        func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            titleObservation?.invalidate()
            titleObservation = nil
            watchedContainer = nil
        }

        private func attach() {
            stop()
            guard let window else { return }
            var watched: [NSView] = []
            for type in Self.buttonTypes {
                guard let button = window.standardWindowButton(type) else { continue }
                watched.append(button)
                if let container = button.superview, !watched.contains(container) {
                    watched.append(container)
                    if watchedContainer == nil { watchedContainer = container }
                }
                if let superContainer = button.superview?.superview, !watched.contains(superContainer) {
                    watched.append(superContainer)
                }
            }
            for view in watched {
                view.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { @Sendable [weak self] _ in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated { self?.align() }
                })
            }
            let windowNames: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                NSWindow.didUpdateNotification,
            ]
            for name in windowNames {
                let isFullScreenExit = name == NSWindow.didExitFullScreenNotification
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { @Sendable [weak self] _ in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated {
                        self?.align()
                        if isFullScreenExit {
                            DispatchQueue.main.async { self?.align() }
                        }
                    }
                })
            }
            titleObservation = window.observe(\.title, options: [.new]) { @Sendable [weak self] _, _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.align() }
            }
        }

        func align() {
            guard aligns, !isAligning, let window, !window.styleMask.contains(.fullScreen) else { return }
            if let currentContainer = window.standardWindowButton(.closeButton)?.superview,
               currentContainer !== watchedContainer {
                attach()
            }
            // Match the spacing set for the window frame.
            let spacing: CGFloat = 22
            let themeFrame = window.contentView?.superview
            var moves: [(NSButton, NSPoint)] = []
            for (index, type) in Self.buttonTypes.enumerated() {
                guard let button = window.standardWindowButton(type), let container = button.superview else { continue }
                if !button.postsFrameChangedNotifications { button.postsFrameChangedNotifications = true }
                let target: NSPoint
                if let themeFrame {
                    let centerInTheme = NSPoint(
                        x: firstButtonCenterX + CGFloat(index) * spacing,
                        y: themeFrame.isFlipped ? centerY : themeFrame.bounds.maxY - centerY
                    )
                    let centerInContainer = container.convert(centerInTheme, from: themeFrame)
                    target = NSPoint(
                        x: centerInContainer.x - button.frame.width / 2,
                        y: centerInContainer.y - button.frame.height / 2
                    )
                } else {
                    target = NSPoint(
                        x: firstButtonCenterX - button.frame.width / 2 + CGFloat(index) * spacing,
                        y: container.frame.height - centerY - button.frame.height / 2
                    )
                }
                if abs(button.frame.origin.x - target.x) > 0.5 || abs(button.frame.origin.y - target.y) > 0.5 {
                    moves.append((button, target))
                }
            }
            guard !moves.isEmpty else { return }
            isAligning = true
            defer { isAligning = false }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for (button, target) in moves {
                button.setFrameOrigin(target)
            }
        }
    }
}

/// Focus mode's quiet title bar (owner, 10 Dec 2026: "when in focus mode the traffic lights were without color, and only
/// showed there color when you hover over them, the same way the little icons inside the traffic lights appear when
/// hovering over them … same goes for the lil file icon i also think it looks better the way it looks when the window
/// isnt focused/selected"): while the window is key, the window buttons look as they do in a window that is not, and the
/// proxy icon is dimmed as it is there; the pointer over the buttons brings their colours back, with the glyphs the system
/// shows on hover, while the proxy icon stays dimmed. The buttons stay AppKit's own (they work, and keyboard and
/// VoiceOver are untouched): a Core Image colour matrix on each button's layer maps its fill and glass rim to the
/// inactive grey, and the tracking area over the group takes it off. A window that is not key already looks this way, so
/// nothing is applied then.
@MainActor
final class FocusQuietChrome: NSObject {
    /// What an inactive window's buttons and proxy icon look like, measured from a window that is not key in light and
    /// dark on macOS (10 Dec 2026).
    enum Look {
        /// Linear-light `CIColorMatrix` weights (`r * R + g * G + b * B + bias`) turning an active traffic-light button
        /// into its inactive grey while keeping its glass rim (dark: 69 fill, 122–127 top/bottom rim; light: 241 fill,
        /// 208–217 outer rim). When the Mac's accent is Graphite the buttons are already neutral, so `flat` is used.
        struct Tone {
            var r: CGFloat
            var g: CGFloat
            var b: CGFloat
            var bias: CGFloat
        }

        static func tone(for type: NSWindow.ButtonType, dark: Bool, graphite: Bool) -> Tone {
            if dark {
                // Dark inactive buttons are a uniform 69/255 grey fill (with a faint glass specular rim the active
                // buttons' lower glow cannot isolate cleanly via a colour matrix without darkening the upper half).
                return Tone(r: 0, g: 0, b: 0, bias: linear(69 / 255))
            }
            if graphite {
                return Tone(r: 0, g: 0, b: 0, bias: linear(238 / 255))
            }
            let (slope, bias): (CGFloat, CGFloat) = switch type {
            case .closeButton: (1.837, 0.260)
            case .miniaturizeButton: (0.837, 0.372)
            default: (1.148, 0.285)
            }
            return Tone(r: 0.2126 * slope, g: 0.7152 * slope, b: 0.0722 * slope, bias: bias)
        }

        /// The proxy icon's strength: its pixels over the same background are half as far from it (measured in both dark
        /// and light: 129/255 vs 129/255 in dark, 218/255 vs 218/255 in light).
        static let iconAlpha: CGFloat = 0.5

        private static func linear(_ srgb: CGFloat) -> CGFloat {
            srgb <= 0.04045 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
        }
    }

    private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var appearanceObservation: NSKeyValueObservation?
    private var area: NSTrackingArea?
    private weak var areaView: NSView?
    private var originals: [ObjectIdentifier: Bool] = [:]
    private var originalIconAlpha: CGFloat?
    private(set) var isHovering = false

    /// Whether the window counts as key; tests stand in for the window server.
    var isKey: (NSWindow) -> Bool = { $0.isKeyWindow }
    /// Where the pointer is, in the window's coordinates.
    var pointer: (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

    /// Quiet buttons while the window is key and the pointer is off them.
    private(set) var isQuiet = false
    /// Dimmed proxy icon while the window is key.
    private(set) var isIconQuiet = false

    func attach(to window: NSWindow) {
        if self.window !== window { detach() }
        let isNew = self.window == nil
        if isNew {
            self.window = window
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                let becameKey = name == NSWindow.didBecomeKeyNotification
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { @Sendable [weak self] _ in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window else { return }
                        if becameKey { self.isHovering = self.pointerInGroup(in: window) }
                        self.refresh()
                    }
                })
            }
            appearanceObservation = window.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh(force: true) }
            }
        }
        updateTracking()
        if isNew {
            isHovering = isKey(window) && pointerInGroup(in: window)
        }
        refresh(force: true)
    }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let area { areaView?.removeTrackingArea(area) }
        area = nil
        areaView = nil
        apply(buttonsQuiet: false, iconQuiet: false, force: true)
        originals = [:]
        originalIconAlpha = nil
        window = nil
        isHovering = false
    }

    /// The view the buttons sit in. The tracking area goes there: the title bar covers the host view's own area, so
    /// events over the buttons never reach one on the host.
    private var bar: NSView? { window?.standardWindowButton(.closeButton)?.superview }

    /// The tracking area over the three buttons; the host calls this when its geometry changes.
    func updateTracking() {
        if let area { areaView?.removeTrackingArea(area) }
        area = nil
        areaView = nil
        guard let bar, let rect = hoverRect() else { return }
        let new = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        bar.addTrackingArea(new)
        area = new
        areaView = bar
    }

    // AppKit sends a tracking area's owner `mouseEntered:`; an NSObject's Swift name would be `mouseEnteredWithEvent:`.
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { setHovering(true) }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { setHovering(false) }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        refresh()
    }

    private func pointerInGroup(in window: NSWindow) -> Bool {
        guard let bar, let rect = hoverRect() else { return false }
        return rect.contains(bar.convert(pointer(window), from: nil))
    }

    /// The buttons' exact group rect in the bar's coordinates, matching AppKit's own glyph-hover tracking area so
    /// colour and the system's hover glyphs appear and disappear together.
    private func hoverRect() -> NSRect? {
        guard let window, let bar else { return nil }
        let frames = Self.buttonTypes.compactMap { type in
            window.standardWindowButton(type).flatMap { $0.superview == nil ? nil : bar.convert($0.bounds, from: $0) }
        }
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    func refresh(force: Bool = false) {
        guard let window else { return }
        let key = isKey(window)
        apply(buttonsQuiet: key && !isHovering, iconQuiet: key, force: force)
    }

    private func apply(buttonsQuiet: Bool, iconQuiet: Bool, force: Bool = false) {
        guard let window else {
            isQuiet = buttonsQuiet
            isIconQuiet = iconQuiet
            return
        }
        if force || buttonsQuiet != isQuiet {
            isQuiet = buttonsQuiet
            let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let graphite = (NSColor.controlAccentColor.usingColorSpace(.sRGB)?.saturationComponent ?? 1) < 0.05
            for type in Self.buttonTypes {
                guard let button = window.standardWindowButton(type) else { continue }
                let id = ObjectIdentifier(button)
                if buttonsQuiet {
                    if originals[id] == nil { originals[id] = button.layerUsesCoreImageFilters }
                    button.wantsLayer = true
                    button.layerUsesCoreImageFilters = true
                    button.layer?.filters = [Self.greyFilter(Look.tone(for: type, dark: dark, graphite: graphite))]
                } else {
                    button.layer?.filters = nil
                    if let original = originals.removeValue(forKey: id) { button.layerUsesCoreImageFilters = original }
                }
            }
        }
        if force || iconQuiet != isIconQuiet {
            isIconQuiet = iconQuiet
            if let icon = window.standardWindowButton(.documentIconButton) {
                if iconQuiet {
                    if originalIconAlpha == nil { originalIconAlpha = icon.alphaValue }
                    icon.alphaValue = Look.iconAlpha
                } else if let original = originalIconAlpha {
                    icon.alphaValue = original
                    originalIconAlpha = nil
                }
            } else if !iconQuiet {
                originalIconAlpha = nil
            }
        }
    }

    /// Maps a button's active colours to its inactive grey and glass rim in linear light, keeping its alpha shape.
    private static func greyFilter(_ tone: Look.Tone) -> CIFilter {
        let filter = CIFilter(name: "CIColorMatrix")!
        let row = CIVector(x: tone.r, y: tone.g, z: tone.b, w: 0)
        filter.setValue(row, forKey: "inputRVector")
        filter.setValue(row, forKey: "inputGVector")
        filter.setValue(row, forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        filter.setValue(CIVector(x: tone.bias, y: tone.bias, z: tone.bias, w: 0), forKey: "inputBiasVector")
        return filter
    }
}

/// The parts of a title bar that are the window's own title when it shows one (focus mode): the proxy icon, which
/// drags the file, and the title text, where Command-click opens the path menu, as in Preview.
@MainActor
enum WindowTitleRegion {
    /// Whether a press at `point` (in the window's coordinates) is on the window's title: its proxy icon, or its text
    /// with Command held.
    static func takesPress(at point: NSPoint, modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> Bool {
        iconContains(point, in: window) || (modifiers.contains(.command) && textContains(point, in: window))
    }

    static func iconContains(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard let icon = shownIcon(in: window) else { return false }
        return icon.bounds.contains(icon.convert(point, from: nil))
    }

    static func textContains(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard shownIcon(in: window) != nil, let text = shownTitle(in: window) else { return false }
        return text.bounds.contains(text.convert(point, from: nil))
    }

    static func shownIcon(in window: NSWindow) -> NSButton? {
        guard let icon = window.standardWindowButton(.documentIconButton), icon.window != nil, !icon.isHidden else { return nil }
        return icon
    }

    /// Command-click on the title's text shows the path menu over the title, as in Preview. The system shows its own
    /// only for the proxy icon in this window, so this one lists the same: the file, then each folder up to the
    /// volume, and choosing one shows it in the Finder. True when it showed.
    static func showsPathMenu(for event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .leftMouseDown, event.modifierFlags.contains(.command),
              textContains(event.locationInWindow, in: window), let url = window.representedURL,
              let icon = shownIcon(in: window), let bar = icon.superview else { return false }
        let menu = pathMenu(for: url)
        // The file's row sits over the title, its icon over the proxy icon.
        let origin = NSPoint(x: icon.frame.minX - 8, y: bar.isFlipped ? icon.frame.minY - 3 : icon.frame.maxY + 3)
        menu.popUp(positioning: menu.items.first, at: origin, in: bar)
        return true
    }

    /// The file and the folders it is in, innermost first.
    static func pathMenu(for url: URL) -> NSMenu {
        let menu = NSMenu()
        var shown: URL? = url.standardizedFileURL
        var child: URL?
        while let current = shown {
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: current.path),
                                  action: #selector(PathReveal.reveal(_:)), keyEquivalent: "")
            item.target = PathReveal.shared
            // A folder opens with the item beneath it selected, as the system's path menu does.
            item.representedObject = child ?? current
            let image = NSWorkspace.shared.icon(forFile: current.path)
            image.size = NSSize(width: 16, height: 16)
            item.image = image
            // The icons tell the file from its folders, as in the system's path menu.
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
            menu.addItem(item)
            let parent = current.deletingLastPathComponent()
            child = current
            shown = parent.path == current.path || current.path == "/" ? nil : parent
        }
        return menu
    }

    @MainActor private final class PathReveal: NSObject {
        static let shared = PathReveal()
        @objc func reveal(_ item: NSMenuItem) {
            guard let url = item.representedObject as? URL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// The field the system draws the window's title in, beside its buttons.
    static func shownTitle(in window: NSWindow) -> NSTextField? {
        guard window.titleVisibility == .visible, !window.title.isEmpty,
              let bar = window.standardWindowButton(.closeButton)?.superview else { return nil }
        func fields(in view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields(in:))
        }
        return fields(in: bar).first { $0.stringValue == window.title && !$0.isHiddenOrHasHiddenAncestor }
    }
}

/// The top bar: drags the window, and a double click does what System Settings says it should.
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ nsView: AreaView, context: Context) {}

    final class AreaView: NSView {
        /// The window's proxy icon (focus mode shows one) is left to the system: pressing and holding it drags the
        /// file, which a window drag from here would take over.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let window, let superview, WindowTitleRegion.iconContains(superview.convert(point, to: nil), in: window) {
                return nil
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                // The file tabs hold the window still while the pointer is on them; here it is on empty title bar.
                window.isMovable = true
                window.performDrag(with: event)
            }
        }
    }
}
