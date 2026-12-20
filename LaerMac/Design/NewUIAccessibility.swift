import AppKit
import SwiftUI

/// The display settings the new interface answers to: Increase Contrast and Reduce Transparency (lead, 10 Dec 2026).
/// They live in one place, read by `NewUITokens` and `newUIGlass(in:)`, so no view checks them on its own. The app's
/// window copies SwiftUI's own values in with `newUIAccessibility()`; tests set them directly.
@MainActor @Observable
final class NewUIAccessibility {
    static let shared = NewUIAccessibility()

    /// Hairlines and borders reach 3:1 and muted text steps up.
    var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    /// Glass and materials fall back to their solid token surface.
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
}

private struct NewUIAccessibilityBridge: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .onChange(of: contrast, initial: true) { _, value in
                NewUIAccessibility.shared.increaseContrast = value == .increased
            }
            .onChange(of: reduceTransparency, initial: true) { _, value in
                NewUIAccessibility.shared.reduceTransparency = value
            }
    }
}

private struct NewUIGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    let liquid: Bool
    let edged: Bool

    func body(content: Content) -> some View {
        if NewUIAccessibility.shared.reduceTransparency {
            // Solid on a near-same canvas, so the glass hairline keeps its edge (1.04:1 without it).
            let tokens = NewUITokens(scheme: scheme)
            // Inside the edge: a centred stroke on a capsule leaves marks past its ends.
            content
                .background(tokens.glassSolid, in: shape)
                .overlay {
                    if edged { shape.strokeBorder(tokens.glassHairline, lineWidth: 0.5).allowsHitTesting(false) }
                }
        } else if liquid {
            if #available(macOS 26, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

extension View {
    /// Copies the system's Increase Contrast and Reduce Transparency into `NewUIAccessibility` for the views below.
    func newUIAccessibility() -> some View {
        modifier(NewUIAccessibilityBridge())
    }

    /// Liquid Glass behind what floats over content (the system material before macOS 26, or always when `liquid`
    /// is false); with Reduce Transparency on, the solid surface the glass stands for. `edged: false` when the
    /// caller draws its own rim, so the solid surface isn't edged twice.
    func newUIGlass<S: InsettableShape>(in shape: S, liquid: Bool = true, edged: Bool = true) -> some View {
        modifier(NewUIGlass(shape: shape, liquid: liquid, edged: edged))
    }
}
