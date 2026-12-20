import SwiftUI

/// Welcome 1, "Corner card": where the old Optional-features card sat, in the sign-in's glass and with no
/// title. Picking Classic or New switches the window behind it at once.
struct WelcomeCornerCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var session = WelcomeSession()
    let close: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        VStack(alignment: .leading, spacing: 10) {
            InterfacePicker()
            VStack(spacing: 8) {
                ForEach(WelcomeFeatures.offered(model: model), id: \.self) { feature in
                    FeatureSwitchRow(feature: feature, isOn: session.binding(feature), isLocked: session.isLocked(feature), showsHelp: false)
                }
            }
            .padding(.horizontal, 4)
            HStack {
                Spacer(minLength: 0)
                OnboardingQuietButton(title: "Done", font: NewUITokens.font(.menu, .semibold), action: finish)
                    .accessibilityIdentifier("onboarding.done")
            }
        }
        .padding(12)
        .frame(width: 280)
        .foregroundStyle(tokens.text)
        .background { OnboardingGlass() }
        .onAppear { session.begin(model: model) }
        .onboardingDismissal(finish)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome")
    }


    private func finish() { session.finish(model: model, close: close) }
}
