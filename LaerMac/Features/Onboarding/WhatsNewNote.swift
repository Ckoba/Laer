import SwiftUI

/// Switches to the new interface from a what's-new version: the switch animates for a click and snaps
/// for a key or with Reduce Motion. The moment is told first, so its own switch is not read as Settings'.
@MainActor func switchToNewInterface(_ usesNewUI: Binding<Bool>, model: AppModel, reduceMotion: Bool) {
    model.onboarding.beginSwitchingInterface()
    let animation = NewHomeInput.pointerAnimation(Motion.reveal, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
    NewHomeInput.animate(animation) { usesNewUI.wrappedValue = true }
}

/// The line under a what's-new title: what the new interface gives a student. Its Home holds the week's
/// schedule, the next lectures with their readings, and what is due, all in one view.
let whatsNewLine = String(localized: "Your week and readings in one place")

/// The version, for the pointer only.
@MainActor var whatsNewVersionHelp: String { "Laer \(LaunchHistory.appVersion)" }

/// What's new 1, "Corner note": a small glass note in the corner of the content area. One row: what is
/// new, and the one click that turns it on. The pill turns into a check, then the note leaves.
struct WhatsNewNote: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    @State private var done = false

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        HStack(spacing: 10) {
            WhatsNewGlyph(ink: \.muted)
            VStack(alignment: .leading, spacing: 1) {
                Text("New interface")
                    .font(NewUITokens.font(.menu, .semibold))
                Text(whatsNewLine)
                    .font(NewUITokens.font(.secondary))
                    .foregroundStyle(tokens.muted)
            }
            .fixedSize()
            OnboardingPill(title: "Try it", done: done, height: 30, action: tryIt)
                .frame(width: 78)
                .accessibilityIdentifier("onboarding.whatsnew.try")
            OnboardingCloseButton(action: close)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .foregroundStyle(tokens.text)
        .background { OnboardingGlass() }
        .fixedSize()
        .help(whatsNewVersionHelp)
        .onboardingDismissal(isActive: !done, close)
        .closesAfterCheck(done, close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What's new")
    }

    private func tryIt() {
        done = true
        switchToNewInterface($usesNewUI, model: model, reduceMotion: reduceMotion)
    }

    private func close() {
        withMotion(Motion.reveal, reduceMotion: reduceMotion) { model.onboarding.finish() }
    }
}
