import SwiftUI

/// Welcome 2, "Centred moment": the sign-in moment carries on. Home stays dimmed and a little blurred
/// (`OnboardingBackdrop`), and the sign-in's stack of glass sits where the school field was: Classic or New,
/// which switches the window behind it, the two features, then the dark pill. One click ends it.
struct WelcomeMoment: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var session = WelcomeSession()
    let close: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        GeometryReader { geometry in
            // The sign-in field's anchor, so the moment arrives where the sign-in left off.
            let anchor = min(256, geometry.size.height * 0.29)
            VStack(spacing: 8) {
                // One glass capsule: the picker's own track is dropped inside it.
                InterfacePicker(height: 36, radius: 16, showsTrack: false)
                    .padding(2)
                    .background { OnboardingGlass(shape: Capsule()) }
                VStack(spacing: 10) {
                    ForEach(WelcomeFeatures.offered(model: model), id: \.self) { feature in
                        FeatureSwitchRow(feature: feature, isOn: session.binding(feature), isLocked: session.isLocked(feature))
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 12)
                .padding(.vertical, 12)
                .background { OnboardingGlass() }
                OnboardingPill(title: "Continue", bindsReturn: true, action: finish)
                    .accessibilityIdentifier("onboarding.done")
            }
            .foregroundStyle(tokens.text)
            .frame(maxWidth: 360)
            .onboardingDismissal(blocksOutsideClicks: true, finish)
            .padding(.horizontal, 16)
            .padding(.top, anchor)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                // A click on the dimmed Home ends the moment and goes no further.
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: finish)
                    .accessibilityHidden(true)
            }
        }
        .onAppear { session.begin(model: model) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome")
    }


    private func finish() { session.finish(model: model, close: close) }
}
