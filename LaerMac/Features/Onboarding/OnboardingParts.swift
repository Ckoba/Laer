import AppKit
import SwiftUI

/// Pieces the welcome versions share. They follow the sign-in field: a floating surface
/// over content, one control per row, and a dark action pill (docs/ui-redesign.md, "Sign-in").

/// The sign-in rows' own surface: a material under a light tint, a faint hairline and a soft shadow. The owner kept
/// it as it was when the rest moved to `FloatingSurface` (decision 0042).
struct SignInSurface<S: InsettableShape>: View {
    @Environment(\.colorScheme) private var scheme
    let shape: S

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        shape.fill(.regularMaterial)
            .overlay { shape.fill(tokens.signInFill) }
            .overlay { shape.strokeBorder(tokens.glassHairline, lineWidth: 0.5) }
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.17), radius: 14, y: 6)
    }
}

extension SignInSurface where S == RoundedRectangle {
    init() {
        self.init(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// The two optional features as they stand when the welcome opens, or as the person has set them since.
struct WelcomeFeatures: Equatable {
    var fetchAhead: Bool
    var briefs: Bool

    init(fetchAhead: Bool, briefs: Bool) {
        self.fetchAhead = fetchAhead
        self.briefs = briefs
    }

    @MainActor init(model: AppModel) {
        self.init(fetchAhead: model.fetchesAhead, briefs: model.briefs.isEnabled)
    }

    /// What the person changed from `initial`; nil leaves that setting alone. Turning briefs on is the only
    /// briefs change: turning them off deletes them, which only Settings does, after its confirmation.
    func changes(from initial: WelcomeFeatures) -> (fetchAhead: Bool?, briefs: Bool?) {
        (
            fetchAhead == initial.fetchAhead ? nil : fetchAhead,
            briefs && !initial.briefs ? true : nil
        )
    }

    enum Feature: CaseIterable {
        case fetchAhead, briefs

        var symbol: String {
            switch self {
            case .fetchAhead: Symbol.save
            case .briefs: Symbol.sparkles
            }
        }

        var title: String {
            switch self {
            case .fetchAhead: String(localized: "Get files early")
            case .briefs: String(localized: "Lecture briefs")
            }
        }

        /// What the feature does: the line under its name, and the pointer's and VoiceOver's hint. The same words as
        /// the Settings subtitle.
        var help: String {
            switch self {
            case .fetchAhead: String(localized: "Keeps upcoming readings ready to open.")
            case .briefs: String(localized: "Uses Apple Intelligence on saved readings.")
            }
        }
    }

    subscript(feature: Feature) -> Bool {
        get { feature == .fetchAhead ? fetchAhead : briefs }
        set { if feature == .fetchAhead { fetchAhead = newValue } else { briefs = newValue } }
    }

    @MainActor static func offered(model: AppModel) -> [Feature] {
        model.briefs.isAvailable ? Feature.allCases : [.fetchAhead]
    }
}

/// The features kept on screen until the welcome closes and then applied, so a switch turned on and off
/// again does nothing. A preview applies nothing at all.
struct WelcomeChoice {
    let initial: WelcomeFeatures
    var features: WelcomeFeatures

    @MainActor init(model: AppModel) {
        initial = WelcomeFeatures(model: model)
        features = initial
    }

    /// Briefs already on can only be turned off in Settings, which confirms it first.
    func isLocked(_ feature: WelcomeFeatures.Feature) -> Bool { feature == .briefs && initial.briefs }

    /// Marks the welcome seen and applies what changed.
    @MainActor @discardableResult func apply(to model: AppModel) -> Task<Void, Never>? {
        guard !model.onboarding.isPreview else { return nil }
        let changes = features.changes(from: initial)
        return Task { await model.dismissOptionalFeaturesPrompt(fetchAhead: changes.fetchAhead, lectureBriefs: changes.briefs) }
    }
}

/// One welcome view's state: the choices as they stood when it appeared, and its single finish.
@MainActor @Observable
final class WelcomeSession {
    private var choice: WelcomeChoice?
    private var finished = false

    func begin(model: AppModel) {
        if choice == nil { choice = WelcomeChoice(model: model) }
    }

    func isOn(_ feature: WelcomeFeatures.Feature) -> Bool { choice?.features[feature] ?? false }
    func isLocked(_ feature: WelcomeFeatures.Feature) -> Bool { choice?.isLocked(feature) ?? false }
    func set(_ feature: WelcomeFeatures.Feature, to isOn: Bool) { choice?.features[feature] = isOn }

    func binding(_ feature: WelcomeFeatures.Feature) -> Binding<Bool> {
        Binding(get: { self.isOn(feature) }, set: { self.set(feature, to: $0) })
    }

    /// Applies what was chosen and closes, once however it is reached (a button, Esc, a click outside).
    func finish(model: AppModel, close: () -> Void) {
        guard !finished else { return }
        finished = true
        (choice ?? WelcomeChoice(model: model)).apply(to: model)
        close()
    }
}

/// A feature with its icon, a short name, what it does and a switch.
struct FeatureSwitchRow: View {
    @Environment(\.colorScheme) private var scheme
    let feature: WelcomeFeatures.Feature
    @Binding var isOn: Bool
    var isLocked = false
    /// The outcome line under the name, as Settings shows it. Off where the card is too narrow for it.
    var showsHelp = true

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        HStack(spacing: 10) {
            Image(systemName: feature.symbol)
                .font(.system(size: GlyphSize.control, weight: .medium))
                .foregroundStyle(tokens.muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title)
                    .font(NewUITokens.font(.menu))
                    .foregroundStyle(tokens.text)
                if showsHelp {
                    Text(feature.help)
                        .font(NewUITokens.font(.secondary))
                        .foregroundStyle(tokens.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            SettingsSwitch(title: feature.title, isOn: $isOn)
                .disabled(isLocked)
                .accessibilityHint(feature.help)
        }
        .help(feature.help)
    }
}

/// The sign-in's dark action pill, which turns into a green check once its action is done.
struct OnboardingPill: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: LocalizedStringKey
    var done = false
    var height: CGFloat = 44
    /// Only a moment that covers the window takes Return; beside Home it would act on a stray keypress.
    var bindsReturn = false
    let action: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let ink: Color = done ? .white : tokens.primaryInk
        NewHomeButton(shaped: true, radius: height / 2, focusAppearance: .init(onSolid: ink), pressScale: 0.97, action: action) {
            ZStack {
                if done {
                    Image(systemName: Symbol.checkmark)
                        .font(NewUITokens.font(.content, .bold))
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                } else {
                    Text(title)
                        .font(NewUITokens.font(height < 40 ? .menu : .content, .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
        }
        .allowsHitTesting(!done)
        .keyboardShortcut(bindsReturn && !done ? .defaultAction : nil)
        .foregroundStyle(ink)
        .background {
            ZStack {
                Capsule().fill(tokens.primaryFill).opacity(done ? 0 : 1)
                Capsule().fill(Color.successFill).opacity(done ? 1 : 0)
            }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
        }
        .animation(reduceMotion ? nil : Motion.stage, value: done)
        .accessibilityLabel(done ? Text("Done") : Text(title))
    }
}

/// A quiet borderless text button, as the sign-in's Change and Cancel.
struct OnboardingQuietButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        NewHomeButton(action: action) {
            Text(title)
                .font(NewUITokens.font(.menu, .semibold))
                .padding(.horizontal, 9)
                .frame(minHeight: 28)
        }
    }
}

extension EnvironmentValues {
    /// True while the command palette is open over a moment: Esc and clicks belong to the palette.
    @Entry var onboardingIsSuspended = false
}

extension View {
    /// Esc, and a click anywhere outside this view in the same window, close it. Esc stops here. A click
    /// still reaches what it was aimed at, unless `blocksOutsideClicks`: a moment that covers the window
    /// ends on that click and nothing under it, with or without an animation.
    func onboardingDismissal(
        blocksOutsideClicks: Bool = false, _ dismiss: @escaping () -> Void
    ) -> some View {
        modifier(OnboardingDismissal(blocksOutsideClicks: blocksOutsideClicks, dismiss: dismiss))
    }
}

private struct OnboardingDismissal: ViewModifier {
    @Environment(\.onboardingIsSuspended) private var suspended
    let blocksOutsideClicks: Bool
    let dismiss: () -> Void
    @State private var frame: CGRect = .zero
    @State private var window: NSWindow?
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        let live = !suspended
        content
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { frame = proxy.frame(in: .global) }
                        .onChange(of: proxy.frame(in: .global)) { _, new in frame = new }
                }
            }
            .background(WindowReader(window: $window))
            .onAppear { if live { install() } }
            .onChange(of: live) { _, live in live ? install() : remove() }
            .onDisappear(perform: remove)
    }

    private func install() {
        guard monitor == nil else { return }
        let blocksOutsideClicks = blocksOutsideClicks
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            guard let window, event.window === window else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                dismiss()
                return nil
            }
            guard let contentView = window.contentView else { return event }
            let local = contentView.convert(event.locationInWindow, from: nil)
            let point = contentView.isFlipped ? local : CGPoint(x: local.x, y: contentView.bounds.height - local.y)
            guard !frame.contains(point) else { return event }
            dismiss()
            return blocksOutsideClicks ? nil : event
        }
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// The window a view is in, for event monitors that should only see that window's events.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView { Reader(window: $window) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Reader: NSView {
        let window_: Binding<NSWindow?>
        init(window: Binding<NSWindow?>) {
            window_ = window
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = self.window
            DispatchQueue.main.async { self.window_.wrappedValue = window }
        }
    }
}
