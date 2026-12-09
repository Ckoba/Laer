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
        VStack(spacing: 10) {
            Image(systemName: icon)
                .symbolRenderingMode(iconTint == nil ? nil : .hierarchical)
                .symbolEffect(.bounce, value: bounce)
                .symbolEffectsRemoved(reduceMotion)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(iconTint ?? tokens.notificationEmptyIcon)
                .accessibilityHidden(true)
            Text(title)
                .font(NewUITokens.font(titleSize))
                .foregroundStyle(tokens.muted)
                .multilineTextAlignment(.center)
            actions()
        }
        .padding(.horizontal, 16)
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
        NewHomeButton(radius: 14, pressScale: 0.97, action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .medium)) }
                Text(title).font(NewUITokens.font(small ? .secondary : .menu, .medium))
            }
            .padding(.horizontal, small ? 10 : 12)
            .frame(minHeight: small ? 26 : 30)
            .background(tokens.tint, in: Capsule())
        }
    }
}
