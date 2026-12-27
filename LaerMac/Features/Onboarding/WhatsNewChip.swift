import SwiftUI

/// What's new 2, "Title bar chip": a quiet chip in the title bar, beside Search, named as the Settings
/// switch is ("Use new UI"). It lives until the next click anywhere else, Esc, or its own click.
struct WhatsNewChip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    @State private var done = false

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        NewHomeButton(shaped: true, radius: 14, action: use) {
            Label {
                Text("Use new UI")
            } icon: {
                Image(systemName: done ? Symbol.checkmark : Symbol.sparkles)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .labelStyle(.titleAndIcon)
            .font(NewUITokens.font(.menu, .medium))
            .foregroundStyle(tokens.text)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Capsule().fill(tokens.tint))
            .overlay(Capsule().strokeBorder(tokens.glassHairline, lineWidth: 0.5))
        }
        .allowsHitTesting(!done)
        .help("Also in Settings")
        .onboardingDismissal(isActive: !done, close)
        .closesAfterCheck(done, close)
        .accessibilityIdentifier("onboarding.whatsnew.chip")
    }

    private func use() {
        done = true
        switchToNewInterface($usesNewUI, model: model, reduceMotion: reduceMotion)
    }

    private func close() {
        withMotion(Motion.base, reduceMotion: reduceMotion) { model.onboarding.finish() }
    }
}
