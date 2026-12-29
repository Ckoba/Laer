import SwiftUI

/// The surface of what floats over scrolling content: nearly solid, what passes under it strongly blurred, lifted by
/// one light shadow below it and with no line around it (decision 0042). Only Increase Contrast draws an edge; Reduce
/// Transparency makes it solid. Views choose a shape and a depth, never their own fill, blur or shadow. It takes the
/// clicks on its empty space, so they never reach what is under it.
struct FloatingSurface<S: InsettableShape>: View {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    var depth = FloatingDepth.control
    /// On the bell's panel, which is lighter than the canvas in Dark: the surface takes the panel's own colour.
    var inPopover = false

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let dark = scheme == .dark
        ZStack {
            if !tokens.reduceTransparency { shape.fill(.regularMaterial) }
            shape.fill(inPopover ? tokens.floatingPopoverFill : tokens.floatingFill)
            if tokens.increaseContrast { shape.strokeBorder(tokens.glassHairline, lineWidth: 0.5).allowsHitTesting(false) }
        }
        .shadow(color: .black.opacity(depth.ambient(dark: dark)), radius: depth.radius, y: depth.offset)
        .shadow(color: .black.opacity(depth.contact(dark: dark)), radius: depth.contactRadius, y: 1)
        .accessibilityHidden(true)
    }
}

/// How far a floating surface stands off the page.
enum FloatingDepth {
    /// Buttons, fields, bars and short messages.
    case control
    /// Panels that open over the page: search, the page drawer, a list of people.
    case panel

    /// A control's blur stays within its offset: above it only the contact shadow's faint edge is left, which draws the
    /// shape on a page of nearly its own colour.
    fileprivate var radius: CGFloat { self == .control ? 3.5 : 24 }
    fileprivate var offset: CGFloat { self == .control ? 4 : 16 }
    fileprivate var contactRadius: CGFloat { self == .control ? 1 : 3 }

    fileprivate func contact(dark: Bool) -> Double {
        switch self {
        case .control: dark ? 0.12 : 0.055
        case .panel: dark ? 0.30 : 0.06
        }
    }

    fileprivate func ambient(dark: Bool) -> Double {
        switch self {
        case .control: dark ? 0.14 : 0.055
        case .panel: dark ? 0.55 : 0.18
        }
    }
}

extension View {
    /// Puts the view on a `FloatingSurface`.
    func floatingSurface<S: InsettableShape>(
        in shape: S, depth: FloatingDepth = .control, inPopover: Bool = false
    ) -> some View {
        background { FloatingSurface(shape: shape, depth: depth, inPopover: inPopover) }
    }
}
