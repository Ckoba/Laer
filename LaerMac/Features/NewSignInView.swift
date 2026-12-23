import LaerCore
import SwiftUI

struct NewSignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = NewSignInSearch()
    /// A click's animation for the stage change that its model work makes later, used once.
    @State private var pendingStageAnimation: Animation?
    var signInStarted: (Bool) -> Void = { _ in }

    private func stageAnimation() -> Animation? {
        NewHomeInput.pointerAnimation(
            Motion.stage,
            pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
    }

    private var stage: SignInOverlay.Stage { .current(model: model, search: search) }

    var body: some View {
        SignInOverlay(
            search: $search, stage: stage,
            canCancelChoice: model.authState == .choosingSite,
            choose: choose,
            retryDirectory: { Task { await model.loadSiteList() } },
            changeSite: {
                let animation = stageAnimation()
                NewHomeInput.animate(animation) { search.edit("") }
                if model.authState == .signingIn {
                    pendingStageAnimation = animation
                    Task { await model.changeInstitution() }
                }
            },
            beginSignIn: beginSignIn,
            cancelSignIn: {
                NewHomeInput.animate(stageAnimation()) { model.cancelBrowserSignIn() }
            },
            stageAnimation: reduceMotion ? nil : pendingStageAnimation,
            reduceMotion: reduceMotion
        )
        .onChange(of: stage.phase) { pendingStageAnimation = nil }
        .task(id: model.authState == .choosingSite) {
            if model.authState == .choosingSite { await model.loadSiteList() }
        }
        .task(id: search.request) {
            guard let request = search.request else { return }
            let result: Result<Site, NewSignInSearch.LookupError>
            do {
                result = .success(try await SiteDirectory().site(shortName: request.shortName))
            } catch APIError.notFound {
                result = .failure(.noMatch)
            } catch {
                result = .failure(.unavailable)
            }
            guard !Task.isCancelled,
                  let site = search.finishLookup(request, result: result) else { return }
            choose(site, signIn: false)
        }
    }

    private func choose(_ site: Site, signIn: Bool) {
        guard !model.isResolvingSite, model.authState == .choosingSite else { return }
        NewHomeInput.animate(stageAnimation()) { search.choose(site) }
        if signIn { beginSignIn() }
    }

    private func beginSignIn() {
        guard !model.isSigningIn else { return }
        let animation = stageAnimation()
        signInStarted(NewHomeInput.isPointer)
        if model.authState == .signingIn {
            NewHomeInput.animate(animation) { model.beginSignIn() }
            return
        }
        guard let site = search.chosenSite else { return }
        pendingStageAnimation = animation
        Task {
            guard !model.isResolvingSite, model.authState == .choosingSite, search.chosenSite == site else { return }
            await model.chooseSite(site)
        }
    }
}

struct SignInOverlay: View {
    enum Stage {
        case search(directory: NewSignInSearch.Directory, sites: [Site])
        case chosen(Site, notice: String?)
        case waiting(Site, canCancel: Bool)
        /// The browser handed back and the account opened: a check, then Home.
        case signedIn(Site)

        /// Choosing, waiting and signed in share one phase, so the Sign in pill morphs through them
        /// in place instead of being swapped for another layout.
        var phase: Int {
            switch self {
            case .search: 0
            case .chosen, .waiting, .signedIn: 1
            }
        }

        @MainActor static func current(model: AppModel, search: NewSignInSearch) -> Stage {
            // Ready also covers the field's exit, which draws its last frames after the check.
            if case .ready = model.authState, let site = model.site { return .signedIn(site) }
            if model.authState == .signingIn, let site = model.site {
                if model.isSigningIn { return .waiting(site, canCancel: model.isWaitingForBrowser) }
                return .chosen(site, notice: model.signInStatus)
            }
            if let site = search.chosenSite {
                if model.isResolvingSite { return .waiting(site, canCancel: false) }
                return .chosen(site, notice: nil)
            }
            return .search(directory: model.siteDirectoryState, sites: model.siteList)
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.signInBackdropStrength) private var backdropStrength
    @State private var fieldFocus = 0
    @Binding var search: NewSignInSearch
    let stage: Stage
    var canCancelChoice = true
    var choose: (Site, Bool) -> Void = { _, _ in }
    var retryDirectory: () -> Void = {}
    var changeSite: () -> Void = {}
    var beginSignIn: () -> Void = {}
    var cancelSignIn: () -> Void = {}
    /// The animation for a stage change that arrives after the click that caused it.
    var stageAnimation: Animation?
    var reduceMotion = false

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private let inputHeight: CGFloat = 52
    private let rowHeight: CGFloat = 48
    /// Every row's leading column: 16 pt in, as wide as the school badge, then 10 pt to the text,
    /// so icons centre on one line and text starts on one guide (56 pt).
    private let iconColumn: CGFloat = 30

    private var isLoadingDirectory: Bool {
        if case .search(.loading, _) = stage { return true }
        return false
    }

    var body: some View {
        GeometryReader { geometry in
            let anchor = min(256, geometry.size.height * 0.29)
            let resultLimit = max(rowHeight, geometry.size.height - anchor - inputHeight - 36)
            SignInHomeSkeleton(isLoadingDirectory: isLoadingDirectory)
                .overlay(alignment: .top) {
                    VStack(spacing: 8) {
                        switch stage {
                        case .search(let directory, let sites):
                            picker(directory: directory, matches: search.matches(in: sites), resultLimit: resultLimit)
                        case .chosen(let site, _), .waiting(let site, _), .signedIn(let site):
                            signInControl(site)
                        }
                    }
                    .id(stage.phase)
                    .transition(.opacity.combined(with: .scale(0.98, anchor: .top)))
                    .frame(maxWidth: 440)
                    .scaleEffect(0.98 + backdropStrength * 0.02, anchor: .top)
                    .padding(.horizontal, 16)
                    .padding(.top, anchor)
                }
        }
        .foregroundStyle(tokens.text)
        .animation(stageAnimation, value: stage.phase)
    }

    /// One control from Sign in to signed in: the school row keeps its place, and the pill under it
    /// morphs from the action to a spinner to a green check. The waiting step's Cancel takes the
    /// school row's trailing slot, where Change sits, so both share one edge and one style.
    private func signInControl(_ site: Site) -> some View {
        let step: PillStep
        var trailing = SchoolAction.change(enabled: false)
        var noticeText: String?
        switch stage {
        case .chosen(_, let notice):
            step = .action(notice == nil ? "Sign in" : "Try again")
            trailing = .change(enabled: true)
            noticeText = notice
        case .waiting(_, let canCancel):
            step = canCancel ? .browser : .completing
            if canCancel { trailing = .cancel }
        default:
            step = .signedIn
        }
        return Group {
            chosenSchool(site, action: trailing)
            if let noticeText {
                notice(Symbol.error) { Text(noticeText) }
                    .transition(.opacity)
            }
            signInPill(step)
        }
    }

    enum PillStep: Equatable {
        case action(LocalizedStringKey)
        case browser, completing, signedIn
    }

    enum SchoolAction: Equatable {
        case change(enabled: Bool)
        case cancel
    }

    private func signInPill(_ step: PillStep) -> some View {
        let isAction = if case .action = step { true } else { false }
        let signedIn = step == .signedIn
        // Dark while it is the action, quiet glass while Laer waits, green once signed in.
        let ink: Color = signedIn ? .white : isAction ? tokens.primaryInk : tokens.text
        let focus = NewUITokens.FocusAppearance(onSolid: ink)
        let content = ZStack {
            switch step {
            case .action(let title):
                Label(title, systemImage: Symbol.website)
                    .labelStyle(SignInActionLabelStyle())
                    .font(NewUITokens.font(.content, .semibold))
                    .transition(pillContentTransition)
            case .browser:
                HStack(spacing: 8) {
                    pillSpinner
                    Text("Continue in your browser")
                        .font(NewUITokens.font(.content, .semibold))
                        .lineLimit(1)
                }
                .transition(pillContentTransition)
            case .completing:
                pillSpinner
                    .transition(pillContentTransition)
            case .signedIn:
                Image(systemName: Symbol.checkmark)
                    .font(NewUITokens.font(.content, .bold))
                    .foregroundStyle(.white)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        return NewHomeButton(shaped: true, radius: 22, focusAppearance: focus, pressScale: 0.97, action: beginSignIn) { content }
            .allowsHitTesting(isAction)
            .keyboardShortcut(isAction ? .defaultAction : nil)
            .foregroundStyle(ink)
            .background {
                ZStack {
                    pillGlass.opacity(isAction || signedIn ? 0 : 1)
                    Capsule().fill(tokens.primaryFill).opacity(isAction ? 1 : 0)
                    Capsule().fill(Color.successFill).opacity(signedIn ? 1 : 0)
                }
                .shadow(color: .black.opacity(isAction || signedIn ? 0.18 : 0), radius: 8, y: 4)
            }
            .animation(reduceMotion ? Motion.crossfade : Motion.stage, value: step)
            .accessibilityElement(children: isAction ? .combine : .ignore)
            .accessibilityLabel(pillAccessibilityLabel(step))
    }

    private var pillGlass: some View {
        Capsule().fill(.regularMaterial)
            .overlay { Capsule().fill(tokens.glass) }
            .overlay { Capsule().strokeBorder(tokens.glassHairline, lineWidth: 0.5) }
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.17), radius: 14, y: 6)
    }

    private func pillAccessibilityLabel(_ step: PillStep) -> Text {
        switch step {
        case .action(let title): Text(title)
        case .browser: Text("Continue in your browser")
        case .completing: Text("Completing sign-in")
        case .signedIn: Text("Signed in")
        }
    }

    /// The step's content leaves and arrives in place, blurred a little so the swap reads as one change.
    private var pillContentTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(BlurReplaceTransition(configuration: .downUp))
    }

    private var pillSpinner: some View {
        signInProgress.accessibilityHidden(true)
    }

    private func picker(
        directory: NewSignInSearch.Directory, matches: [Site], resultLimit: CGFloat
    ) -> some View {
        let selected = search.selectedSite(in: matches)
        let pasted = search.addressHost != nil
        let isLookingUp = search.request != nil
        return Group {
            HStack(spacing: 10) {
                Image(systemName: pasted ? Symbol.link : Symbol.search)
                    .foregroundStyle(tokens.muted)
                    .frame(width: iconColumn)
                    .accessibilityHidden(true)
                NewHomeSearchField(
                    text: Binding(get: { search.query }, set: { search.edit($0) }),
                    placeholder: String(localized: "School name or itslearning address"),
                    move: { search.move($0, in: matches) },
                    submit: {
                        switch search.submission(in: matches) {
                        case .choose(let site): choose(site, false)
                        case .lookUp(let fallback): search.startLookup(fallback: fallback)
                        case .nothing: break
                        }
                    },
                    cancel: { search.edit("") }
                )
                .id(fieldFocus)
                .frame(height: 24)
                .accessibilityIdentifier("redesigned-institution-search")
                if isLookingUp {
                    signInProgress
                        .frame(width: 28, height: 28)
                        .accessibilityLabel("Finding school")
                } else if !search.query.isEmpty {
                    NewHomeButton(action: {
                        search.edit("")
                        fieldFocus += 1
                    }) {
                        Image(systemName: Symbol.clearField)
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 14))
                            .foregroundStyle(tokens.muted)
                            .frame(width: 30, height: 28)
                    }
                    .accessibilityLabel("Clear search")
                    .help("Clear search")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: inputHeight)
            .background { glass() }

            if !matches.isEmpty {
                results(matches, selected: selected, pasted: pasted, limit: resultLimit)
                if pasted, let selected {
                    primary("Sign in") { choose(selected, true) }
                }
            } else if let feedback = search.feedback(matches: matches, directory: directory) {
                feedbackPanel(feedback)
            }
        }
    }

    private func results(_ matches: [Site], selected: Site?, pasted: Bool, limit: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(matches, id: \.self) { site in
                        NewHomeButton(selected: site == selected, radius: 12, action: { choose(site, false) }) {
                            HStack(spacing: 10) {
                                schoolIcon(site, selected: site == selected)
                                schoolLabel(site)
                                if site == selected {
                                    Image(systemName: pasted ? Symbol.checkmark : Symbol.returnKey)
                                        .foregroundStyle(tokens.muted)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: rowHeight)
                        }
                        .id(site)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(286, limit, CGFloat(matches.count) * (rowHeight + 2) - 2))
            .onChange(of: selected) { _, site in
                if let site { proxy.scrollTo(site) }
            }
        }
        .padding(6)
        .background { glass() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Matching institutions")
    }

    private func chosenSchool(_ site: Site, action: SchoolAction) -> some View {
        HStack(spacing: 10) {
            schoolIcon(site, selected: true)
            schoolLabel(site, titleLines: 2)
            ZStack(alignment: .trailing) {
                switch action {
                case .change(let enabled):
                    quiet("Change", action: changeSite)
                        .keyboardShortcut(enabled && canCancelChoice ? .cancelAction : nil)
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
                        .transition(.opacity)
                case .cancel:
                    quiet("Cancel", action: cancelSignIn)
                        .keyboardShortcut(.cancelAction)
                        .help("Stop waiting for the browser")
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : Motion.crossfade, value: action)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(minHeight: inputHeight)
        .background { glass() }
    }

    private func schoolIcon(_ site: Site, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Text(NewSignInSearch.badge(for: site.title, locale: locale))
            .font(NewUITokens.font(.secondary, .semibold))
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            .foregroundStyle(selected ? tokens.text : tokens.muted)
            .frame(width: 30, height: 30)
            .background(selected ? tokens.card : tokens.tint, in: shape)
            .accessibilityHidden(true)
    }

    private func schoolLabel(_ site: Site, titleLines: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(site.title)
                .font(NewUITokens.font(.content, .semibold))
                .lineLimit(titleLines)
            Text(site.baseURL.host() ?? site.shortName)
                .font(NewUITokens.font(.secondary))
                .foregroundStyle(tokens.muted)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(site.title)
    }

    @ViewBuilder
    private func feedbackPanel(_ feedback: NewSignInSearch.Feedback) -> some View {
        switch feedback {
        case .directoryUnavailable:
            notice(Symbol.directoryOffline) {
                Text("School directory unavailable")
                if search.shortName == nil {
                    Text("Enter a school’s itslearning address.").foregroundStyle(tokens.muted)
                }
            } action: {
                quiet("Retry", action: retryDirectory)
            }
            if search.canLookUp {
                quiet("Look up school") { search.startLookup() }
                    .background { glass() }
            }
        case .noMatch, .lookupUnavailable:
            notice(feedback == .noMatch ? Symbol.search : Symbol.error) {
                if feedback == .noMatch {
                    Text("No school found")
                    Text("Enter another name or an itslearning address.").foregroundStyle(tokens.muted)
                } else {
                    Text("School lookup unavailable")
                }
                if search.canLookUp {
                    quiet(feedback == .noMatch ? "Look up school" : "Retry lookup") { search.startLookup() }
                }
            }
        }
    }

    private func notice<Content: View>(_ symbol: String?, @ViewBuilder content: () -> Content) -> some View {
        notice(symbol, content: content, action: { EmptyView() })
    }

    private func notice<Content: View, Action: View>(
        _ symbol: String?, @ViewBuilder content: () -> Content, @ViewBuilder action: () -> Action
    ) -> some View {
        notice(symbol, content: content, action: action) {
            if let symbol {
                if symbol == Symbol.error {
                    // A solid badge with a contrasting mark: the hierarchical tint fades to a dim disc on dark glass.
                    Image(systemName: symbol)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(tokens.courseOverdueMark, tokens.courseOverdue)
                } else {
                    Image(systemName: symbol)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tokens.muted)
                }
            } else {
                signInProgress
            }
        }
    }

    private func notice<Content: View, Action: View, Icon: View>(
        _ symbol: String?, @ViewBuilder content: () -> Content, @ViewBuilder action: () -> Action,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 10) {
            ZStack(content: icon)
            .frame(width: iconColumn, height: 20)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3, content: content)
                .font(NewUITokens.font(.menu))
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
        .background { glass() }
    }

    private var signInProgress: some View {
        ProgressView().controlSize(.small).tint(tokens.muted)
    }

    private func quiet(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        NewHomeButton(action: action) {
            Text(title)
                .font(NewUITokens.font(.menu, .medium))
                .padding(.horizontal, 9)
                .frame(minHeight: 28)
        }
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        return NewHomeButton(shaped: true, radius: 22, focusAppearance: .init(onSolid: tokens.primaryInk), pressScale: 0.97, action: action) {
            Label(title, systemImage: Symbol.website)
                .labelStyle(SignInActionLabelStyle())
                .font(NewUITokens.font(.content, .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
        }
        .foregroundStyle(tokens.primaryInk)
        .background(tokens.primaryFill, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
    }

    private func glass() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return shape.fill(.regularMaterial)
            .overlay { shape.fill(tokens.glass) }
            .overlay { shape.strokeBorder(tokens.glassHairline, lineWidth: 0.5) }
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.17), radius: 14, y: 6)
    }
}

private struct SignInActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.title
            configuration.icon.accessibilityHidden(true)
        }
    }
}
