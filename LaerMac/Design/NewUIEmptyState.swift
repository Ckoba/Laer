import SwiftUI

struct NewUIEmptyState<Actions: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: String
    let title: LocalizedStringKey
    /// Content size where the empty state fills a content list (Home's notifications), menu size elsewhere.
    var titleSize: NewUITokens.TextSize = .menu
    /// A hue for a glyph that reports a good outcome (All cleared); muted otherwise.
    var iconTint: Color? = nil
    /// Bumped by the caller to bounce the glyph once; Reduce Motion removes the effect.
    var bounce = 0
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        VStack(spacing: Space.s8) {
            Image(systemName: icon)
                .symbolRenderingMode(iconTint == nil ? nil : .hierarchical)
                .symbolEffect(.bounce, value: bounce)
                .symbolEffectsRemoved(reduceMotion)
                .font(.system(size: GlyphSize.hero))
                .foregroundStyle(iconTint ?? tokens.notificationEmptyIcon)
                .accessibilityHidden(true)
            Text(title)
                .font(NewUITokens.font(titleSize))
                .foregroundStyle(tokens.muted)
                .multilineTextAlignment(.center)
            actions()
        }
        .padding(.horizontal, Space.s16)
        .frame(maxWidth: .infinity)
    }
}

/// A small pill button for an action in an empty or error state.
struct NewUIEmptyAction: View {
    @Environment(\.colorScheme) private var scheme
    let title: LocalizedStringKey
    var symbol: String? = nil
    var small = false
    let action: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        NewHomeButton(shaped: true, radius: Size.control / 2, pressScale: 0.97, action: action) {
            HStack(spacing: Space.s6) {
                if let symbol { Image(systemName: symbol).font(.system(size: GlyphSize.control, weight: .medium)) }
                Text(title).font(NewUITokens.font(small ? .secondary : .menu, .medium))
            }
            .padding(.horizontal, small ? Space.s8 : Space.s12)
            .frame(minHeight: small ? Size.controlSmall : Size.control)
            .background(tokens.tint, in: Capsule())
        }
    }
}
