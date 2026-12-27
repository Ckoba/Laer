import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var signInStartedByPointer = false
    /// Home's skeleton, kept over Home after a sign-in until Home has its first read.
    @State private var entrySkeleton = false

    private var isReady: Bool {
        if case .ready = model.authState { return true }
        return false
    }

    /// The sign-in field stays up through the check after a finished sign-in, in either interface.
    private var showsSignIn: Bool {
        model.authState == .choosingSite || model.authState == .signingIn || model.showsSignInCompletion
    }

    var body: some View {
        @Bindable var model = model
        ZStack {
            switch model.authState {
            case .choosingSite, .signingIn:
                // The sign-in field below carries its own backdrop.
                EmptyView()
            case .launching:
                if usesNewUI {
                    SignInHomeSkeleton().ignoresSafeArea()
                } else {
                    Color.rail.ignoresSafeArea()
                }
            case .ready:
                MainView()
                    .modifier(OnboardingBackdrop())
                    .transition(.opacity)
                    .onAppear { Perf.mark("main view mounted") }
            }
            if entrySkeleton, usesNewUI {
                // The sign-in backdrop without its blur and dim, until Home has something to show.
                SignInHomeSkeleton()
                    .environment(\.signInBackdropStrength, 0)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(1)
            }
            if isReady {
                OnboardingLayer(suspended: model.navigation.isPaletteOpen)
                    .zIndex(1.5)
            }
            if showsSignIn {
                NewSignInView { signInStartedByPointer = $0 }
                    .transition(.asymmetric(insertion: .identity, removal: signInRemoval))
                    .ignoresSafeArea(.container, edges: .top)
                    .zIndex(2)
            }
        }
        .animation(
            NewHomeInput.pointerAnimation(
                Motion.reveal,
                pointer: isReady && signInStartedByPointer && !model.showsSignInCompletion,
                reduceMotion: reduceMotion
            ),
            value: isReady
        )
        .onChange(of: isReady) { _, ready in
            if !ready {
                signInStartedByPointer = false
                entrySkeleton = false
            }
        }
        // The welcome or what's-new note follows a beat after Home is up, never over the sign-in check.
        .task(id: isReady && !model.showsSignInCompletion) {
            guard isReady, !model.showsSignInCompletion else { return }
            try? await Task.sleep(for: Motion.onboardingDelay)
            guard !Task.isCancelled, model.onboarding.shown == nil else { return }
            withMotion(Motion.reveal, reduceMotion: reduceMotion) { model.showOnboardingIfDue(usesNewUI: usesNewUI) }
        }
        .task(id: model.showsSignInCompletion) {
            guard model.showsSignInCompletion else { return }
            await handOffToHome()
        }
        // Anything the person does, and any banner, ends the hand-off at once rather than behind it.
        .onChange(of: model.navigation.selection) { endHandOff() }
        .onChange(of: model.viewerItem?.id) { endHandOff() }
        .onChange(of: usesNewUI) {
            endHandOff()
            model.onboarding.interfaceDidChange()
        }
        .onChange(of: model.sessionNotice) { _, notice in if notice != nil { endHandOff() } }
        .onDisappear { endHandOff() }
        .onChange(of: model.homeHasFirstRead) { _, hasRead in
            if hasRead, entrySkeleton, !model.showsSignInCompletion { reveal { entrySkeleton = false } }
        }
        .task(id: entrySkeleton && !model.showsSignInCompletion) {
            // Home's own loading takes over when the first read is slow.
            guard entrySkeleton, !model.showsSignInCompletion else { return }
            try? await Task.sleep(for: Motion.entrySkeletonLimit)
            guard !Task.isCancelled else { return }
            reveal { entrySkeleton = false }
        }
        .confirmsLocalDataRemoval(isPresented: $model.confirmsRemovingLocalData, model: model)
        .confirmsInstitutionChange(isPresented: $model.confirmsChangingInstitution, model: model)
        .tint(Color.accent)
        .appliesAppearance()
        #if DEBUG
        // Screenshot tests pick an appearance without changing the system's.
        .preferredColorScheme(Self.testAppearance)
        #endif
    }

    /// How the field leaves. The redesigned Home takes over from the sharp skeleton as the backdrop's blur and dim
    /// clear. The classic Home has no skeleton, so the whole field, backdrop included, crossfades into it.
    private var signInRemoval: AnyTransition {
        usesNewUI && !reduceMotion ? .blurClearing : .opacity
    }

    /// Check, then Home's skeleton, then Home: the field leaves after one beat, and the skeleton
    /// stays only while Home has nothing to show yet, so a ready Home is never held back.
    /// The classic Home has no skeleton: check, then a crossfade.
    private func handOffToHome() async {
        entrySkeleton = usesNewUI && !model.homeHasFirstRead
        try? await Task.sleep(for: Motion.signInCheckHold)
        guard !Task.isCancelled else {
            // The window closed during the check: a reopened window starts on Home, not a stale check.
            model.finishSignInCompletion()
            return
        }
        reveal {
            if model.homeHasFirstRead { entrySkeleton = false }
            model.finishSignInCompletion()
        }
    }

    private func endHandOff() {
        guard entrySkeleton || model.showsSignInCompletion else { return }
        reveal {
            entrySkeleton = false
            model.finishSignInCompletion()
        }
    }

    /// Calm motion for the hand-off; Reduce Motion keeps only a short crossfade.
    private func reveal(_ body: () -> Void) {
        withMotion(reduceMotion ? Motion.crossfade : Motion.reveal, reduceMotion: false, body)
    }

    #if DEBUG
    private static var testAppearance: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "LaerUITestAppearance") {
        case "Light": .light
        case "Dark": .dark
        default: nil
        }
    }
    #endif
}

private struct SignInDeparture: ViewModifier, Animatable {
    nonisolated var amount: CGFloat

    nonisolated var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.signInBackdropStrength, amount)
    }
}

extension AnyTransition {
    /// A backdrop leaving as the sign-in's does: it fades while its blur and dim clear onto what is behind.
    static var blurClearing: AnyTransition {
        .opacity.combined(with: .modifier(active: SignInDeparture(amount: 0), identity: SignInDeparture(amount: 1)))
    }
}

extension EnvironmentValues {
    @Entry var signInBackdropStrength: CGFloat = 1
}
