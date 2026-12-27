import SwiftUI

/// Draws the welcome or what's-new version that `Onboarding` shows, above the main window's content.
/// The title bar chip and the corner note are drawn by the window itself, beside the content they sit in.
/// The layer stays mounted while the command palette is open over it, so a moment keeps its state
/// (switches, the check hold) and is never reset or brought back; it is only hidden and quiet meanwhile.
struct OnboardingLayer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    let suspended: Bool

    var body: some View {
        ZStack {
            switch model.onboarding.shown {
            case .welcome(1):
                WelcomeCornerCard(close: close)
                    .padding(Space.s16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.offset(y: 12).combined(with: .opacity))
            case .welcome(2):
                WelcomeMoment(close: close)
                    .transition(.opacity.combined(with: .scale(0.98, anchor: .top)))
            case .welcome(3):
                WelcomeStrip(close: close)
                    .padding(.horizontal, Space.s16)
                    .padding(.bottom, Space.s16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.offset(y: 12).combined(with: .opacity))
            case .whatsNew(3):
                WhatsNewSpotlight(close: close)
                    // Over the title bar too, as the sign-in's backdrop is.
                    .ignoresSafeArea(.container, edges: .top)
                    // As the sign-in leaves: the blur and dim clear into the new Home, which the
                    // person has just turned on. Not now, or Reduce Motion, only fades.
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: usesNewUI && !reduceMotion ? .blurClearing : .opacity
                    ))
            case .welcome, .whatsNew, nil:
                EmptyView()
            }
        }
        .id(model.onboarding.generation)
        .opacity(suspended ? 0 : 1)
        .allowsHitTesting(!suspended)
        .accessibilityHidden(suspended)
        .disabled(suspended)
        .environment(\.onboardingIsSuspended, suspended)
    }

    private func close() {
        withMotion(Motion.reveal, reduceMotion: reduceMotion) { model.onboarding.finish() }
    }
}

/// What a version does to Home behind it. Only the centred welcome dims and frosts it, as the sign-in
/// does, and while it covers the window Home is out of reach of the pointer, Tab and VoiceOver.
struct OnboardingBackdrop: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // The palette opens over the moment and keeps working, so it is neither dimmed nor locked.
        let covered = model.onboarding.shown?.isModal == true && !model.navigation.isPaletteOpen
        let strength: CGFloat = model.onboarding.shown == .welcome(2) && covered ? 1 : 0
        // A see-through material rather than `blur`, which skips Home's AppKit-backed lists.
        content
            .overlay {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.6)
                    Color.black.opacity(scheme == .dark ? 0.28 : 0.13)
                }
                .opacity(strength)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .disabled(covered)
            .accessibilityHidden(covered)
    }
}

#if DEBUG
extension AppModel {
    /// Shows a moment from the Debug menu, with the same entrance as a real one. A preview changes none of
    /// the person's settings or data and marks nothing seen.
    func previewOnboarding(_ moment: Onboarding.Moment) {
        withMotion(Motion.reveal, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            onboarding.show(moment, isPreview: true)
        }
    }
}
#endif
