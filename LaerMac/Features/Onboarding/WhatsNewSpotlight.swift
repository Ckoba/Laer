import SwiftUI

/// What's new 3, "Spotlight": the bold one, in the spirit of the sign-in. The new Home's skeleton rises
/// over the classic window, dimmed and blurred as at sign-in, with one glass row and one pill where the
/// school field sat. "Use new UI" checks, then the blur clears into the real new Home; Not now, Esc or a
/// click on the backdrop fades it back to the classic window.
struct WhatsNewSpotlight: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    @State private var done = false
    @State private var closing = false
    let close: @MainActor @Sendable () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        GeometryReader { geometry in
            let anchor = min(256, geometry.size.height * 0.29)
            ZStack(alignment: .top) {
                SignInHomeSkeleton()
                    .contentShape(Rectangle())
                    .allowsHitTesting(true)
                    .onTapGesture(perform: notNow)
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        WhatsNewGlyph(ink: \.text)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("New interface").font(NewUITokens.font(.content, .semibold))
                            Text(whatsNewLine).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        OnboardingQuietButton(title: "Not now", action: notNow)
                            .disabled(done)
                            .accessibilityIdentifier("onboarding.whatsnew.notnow")
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 52)
                    .background { OnboardingGlass() }
                    OnboardingPill(title: "Use new UI", done: done, bindsReturn: true, action: use)
                        .accessibilityIdentifier("onboarding.whatsnew.use")
                }
                .foregroundStyle(tokens.text)
                .frame(maxWidth: 440)
                // Before the padding, so a click in the empty band above the card dismisses too.
                .onboardingDismissal(isActive: !done, blocksOutsideClicks: true, notNow)
                .padding(.horizontal, 16)
                .padding(.top, anchor)
            }
        }
        .closesAfterCheck(done, close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What's new")
    }

    private func use() {
        // The real new Home settles behind the skeleton during the check, so the clearing blur reveals it.
        model.onboarding.beginSwitchingInterface()
        usesNewUI = true
        done = true
    }

    private func notNow() {
        guard !done, !closing else { return }
        closing = true
        close()
    }
}
