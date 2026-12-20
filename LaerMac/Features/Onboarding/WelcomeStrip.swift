import SwiftUI

/// Welcome 3, "Bottom strip": the least there. One glass capsule at the bottom of the window, like a
/// toolbar: Classic or New, the two features as on/off chips, Done. Nothing over Home's content above it.
/// In a narrow window or a long language the chips shrink to their icons.
struct WelcomeStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var session = WelcomeSession()
    let close: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        ViewThatFits(in: .horizontal) {
            strip(compact: false, tokens: tokens)
            strip(compact: true, tokens: tokens)
        }
        .onAppear { session.begin(model: model) }
        .onboardingDismissal(finish)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome")
    }

    private func strip(compact: Bool, tokens: NewUITokens) -> some View {
        HStack(spacing: 6) {
            InterfacePicker(height: 28, radius: 14)
                .frame(width: 170)
            divider(tokens)
            ForEach(WelcomeFeatures.offered(model: model), id: \.self) { feature in
                chip(feature, compact: compact)
            }
            divider(tokens)
            OnboardingPill(title: "Done", height: 30, action: finish)
                .frame(width: 72)
                .accessibilityIdentifier("onboarding.done")
        }
        .padding(5)
        .foregroundStyle(tokens.text)
        .background { OnboardingGlass(shape: Capsule()) }
        .fixedSize()
    }

    private func divider(_ tokens: NewUITokens) -> some View {
        Rectangle().fill(tokens.glassHairline).frame(width: 0.5, height: 18).accessibilityHidden(true)
    }

    private func chip(_ feature: WelcomeFeatures.Feature, compact: Bool) -> some View {
        StripFeatureChip(feature: feature, isOn: session.binding(feature), compact: compact)
            .disabled(session.isLocked(feature))
    }

    private func finish() { session.finish(model: model, close: close) }
}

/// A check marks the selected features. Compact chips keep their feature icon even when both are on.
struct StripFeatureChip: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    let feature: WelcomeFeatures.Feature
    @Binding var isOn: Bool
    let compact: Bool

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        NewHomeButton(selected: isOn, radius: 15, pressScale: 0.97) {
            let animation = NewHomeInput.pointerAnimation(Motion.press, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
            NewHomeInput.animate(animation) { isOn.toggle() }
        } label: {
            HStack(spacing: Space.s4) {
                Image(systemName: isOn ? Symbol.saved : Symbol.unchecked)
                    .frame(width: Size.icon)
                if compact {
                    Image(systemName: feature.symbol).frame(width: Size.icon)
                } else {
                    Text(feature.title).fixedSize()
                }
            }
            .font(NewUITokens.font(.menu, .medium))
            .foregroundStyle(isOn ? tokens.text : tokens.muted)
            .padding(.horizontal, compact ? Space.s8 : Space.s12)
            .frame(minHeight: 30)
        }
        .background(tokens.tint, in: Capsule())
        .overlay {
            Capsule().strokeBorder(tokens.glassHairline, lineWidth: 0.5).allowsHitTesting(false)
        }
        .opacity(isEnabled ? 1 : 0.6)
        .help(feature.help)
        .accessibilityRepresentation {
            Toggle(feature.title, isOn: $isOn)
                .accessibilityHint(feature.help)
        }
    }
}
