import AppKit
import LaerCore
import SwiftUI

struct RedesignedSettingsView: View {
    enum Pane: CaseIterable {
        case general, files, search, account

        var title: String {
            switch self {
            case .general: String(localized: "General")
            case .files: String(localized: "Files")
            case .search: String(localized: "Search")
            case .account: String(localized: "Account")
            }
        }

        var icon: String { icon(selected: false) }

        func icon(selected: Bool) -> String {
            switch self {
            case .general: selected ? Symbol.settingsFilled : Symbol.settings
            case .files: selected ? Symbol.folderFilled : Symbol.folder
            case .search: Symbol.search
            case .account: selected ? Symbol.accountFilled : Symbol.account
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow

    @AppStorage(Appearance.key) private var appearance = Appearance.system
    @AppStorage(LaerScenePreferences.showsMenuBarKey) private var showsMenuBarExtra = true
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    @AppStorage(AppModel.fetchesAheadKey) private var fetchesAhead = false
    @AppStorage("LaerSearchOnline") private var onlineEnabled = false
    @AppStorage("LaerIndexArchivedCourses") private var indexArchived = false
    @AppStorage(AppModel.searchOCRPreference) private var recognizesScans = false

    @State private var pane: Pane
    @State private var confirmation: SettingsConfirmation?
    @State private var windowFit = SettingsWindowFit()
    @FocusState private var tabsFocused: Bool
    @FocusState private var appearanceFocused: Bool

    init(initialPane: Pane = .general) {
        _pane = State(initialValue: initialPane)
    }

    private var colors: SettingsColors { SettingsColors(scheme: scheme) }

    var body: some View {
        VStack(spacing: 0) {
            tabs
                .padding(.top, 4)
                .padding(.bottom, 10)
            // The outgoing pane goes at once and the incoming one fades in, so two layouts never show stacked.
            // The window follows the content's height itself (see SettingsWindowFit).
            ZStack(alignment: .top) {
                VStack(spacing: 16) {
                    switch pane {
                    case .general: generalPane
                    case .files: filesPane
                    case .search: searchPane
                    case .account: accountPane
                    }
                }
                .id(pane)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .font(.system(size: 14))
        .foregroundStyle(colors.ui.text)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { windowFit.fit(toContentHeight: $0) }
        // The window is sized by AppKit, so it may be a frame off the content, smaller or larger: the content
        // keeps its top edge either way.
        .modifier(SettingsTopPinned())
        .background { colors.canvas.ignoresSafeArea() }
        .background { SettingsWindowReader(fit: windowFit) }
        .navigationTitle(pane.title)
        .onChange(of: fetchesAhead) { model.setFetchesAhead(fetchesAhead) }
        .onChange(of: indexArchived) { Task { await model.changeSearchCoverage() } }
        .onChange(of: recognizesScans) { model.updateSearchOCR() }
        .sheet(item: $confirmation) { request in
            SettingsConfirmationSheet(request: request) {
                confirmation = nil
            } confirm: {
                confirmation = nil
                perform(request)
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Pane.allCases, id: \.self) { item in
                let selected = item == pane
                SettingsButton(
                    fill: selected ? colors.ui.press : .clear, radius: 10,
                    groupFocused: selected && tabsFocused, selected: selected, usesGroupFocus: true
                ) {
                    let animation = NewHomeInput.pointerAnimation(
                        Motion.base, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
                    )
                    windowFit.animatesFit = animation != nil && item != pane
                    NewHomeInput.animate(animation) { pane = item }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon(selected: selected))
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 17))
                            .accessibilityHidden(true)
                        Text(item.title)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(selected ? colors.ui.text : colors.ui.muted)
                    .frame(width: 72, height: 48)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
        .focusable()
        .focusEffectDisabled()
        .focused($tabsFocused)
        .onKeyPress(.leftArrow) { stepPane(-1); return .handled }
        .onKeyPress(.rightArrow) { stepPane(1); return .handled }
        .onKeyPress(.home) { pane = .general; return .handled }
        .onKeyPress(.end) { pane = .account; return .handled }
    }

    private func stepPane(_ step: Int) {
        let panes = Pane.allCases
        guard let current = panes.firstIndex(of: pane) else { return }
        pane = panes[(current + step + panes.count) % panes.count]
    }

    @ViewBuilder private var generalPane: some View {
        SettingsGroup {
            SettingsRow(title: String(localized: "Appearance")) { appearancePicker }
            SettingsRule()
            toggleRow("Show Laer in the menu bar", isOn: $showsMenuBarExtra)
            SettingsRule()
            toggleRow("Use new UI", isOn: $usesNewUI)
        }
        if model.briefs.isAvailable {
            SettingsGroup {
                toggleRow(
                    "Make lecture briefs on this Mac",
                    subtitle: "Uses Apple Intelligence on saved readings.",
                    icon: Symbol.sparkles,
                    iconTint: colors.briefsTile,
                    isOn: Binding(get: { model.briefs.isEnabled }, set: { enabled in
                        if enabled { Task { await model.setOnDeviceBriefs(true) } }
                        else { confirmation = .briefs }
                    })
                )
            }
        }
    }

    private var appearancePicker: some View {
        HStack(spacing: 2) {
            ForEach(Appearance.allCases, id: \.self) { choice in
                let selected = choice == appearance
                SettingsButton(
                    radius: 7,
                    groupFocused: selected && appearanceFocused, selected: selected, usesGroupFocus: true
                ) {
                    SegmentSlide.change(reduceMotion: reduceMotion) { appearance = choice }
                } label: {
                    Text(choice.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? colors.ui.text : colors.ui.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .segmentPillAnchor(selected)
            }
        }
        .segmentPill(selection: appearance) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(colors.segment)
        }
        .padding(2)
        .background(colors.ui.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
        .focusable()
        .focusEffectDisabled()
        .focused($appearanceFocused)
        .onKeyPress(.leftArrow) { stepAppearance(-1); return .handled }
        .onKeyPress(.rightArrow) { stepAppearance(1); return .handled }
        .onKeyPress(.upArrow) { stepAppearance(-1); return .handled }
        .onKeyPress(.downArrow) { stepAppearance(1); return .handled }
    }

    private func stepAppearance(_ step: Int) {
        let choices = Appearance.allCases
        guard let current = choices.firstIndex(of: appearance) else { return }
        appearance = choices[(current + step + choices.count) % choices.count]
    }

    @ViewBuilder private var filesPane: some View {
        SettingsGroup {
            toggleRow(
                "Get files before you open them", subtitle: "Keeps upcoming readings ready to open.",
                isOn: $fetchesAhead
            )
        }
        SavedFilesSettings {
            SettingsRow(title: String(localized: "Location")) {
                SettingsButton {
                    NSWorkspace.shared.activateFileViewerSelecting([model.localDataRoot])
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: Symbol.folderFilled)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(colors.ui.courseKindColor(.folder))
                        Text("Application Support")
                        Image(systemName: Symbol.forward)
                            .font(.system(size: 9, weight: .semibold))
                        Text("Laer")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(colors.ui.muted)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                }
                .accessibilityLabel("Show Laer data in Finder")
                .padding(.trailing, -8)
                .disabled(!FileManager.default.fileExists(atPath: model.localDataRoot.path))
            }
        }
    }

    private var searchPane: some View {
        VStack(spacing: 16) {
            SettingsGroup {
                toggleRow(
                    "Search itslearning online", subtitle: "Includes results from your institution.",
                    isOn: Binding(get: { onlineEnabled }, set: { enabled in
                        if enabled { confirmation = .online }
                        else { onlineEnabled = false }
                    })
                )
                SettingsRule()
                toggleRow("Index archived courses", isOn: $indexArchived)
            }
            SettingsGroup {
                toggleRow(
                    "Recognize text in scans and images",
                    subtitle: recognizesScans && model.searchOCRPowerPaused ? "Paused in Low Power Mode" : nil,
                    isOn: $recognizesScans
                )
                .disabled(model.searchOCRIsClearing)
                SettingsRule()
                SettingsRow(title: String(localized: "Recognized text")) {
                    action("Remove…") { confirmation = .recognizedText }
                        .accessibilityLabel("Remove recognized text")
                        .disabled(model.searchOCRIsClearing || model.searchIndex == nil)
                }
            }
            SettingsGroup {
                SettingsRow(title: String(localized: "Search index")) {
                    if model.isIndexing {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Indexing")
                    } else if model.searchIndexFailed {
                        HStack(spacing: 4) {
                            Image(systemName: Symbol.error)
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(colors.ui.courseOverdue)
                                .accessibilityHidden(true)
                            Text("Can’t be read")
                        }
                        .font(.system(size: 12))
                    }
                    action("Rebuild") { Task { await model.rebuildSearchIndex() } }
                        .disabled(model.isIndexing || model.searchOCRIsClearing || model.snapshots == nil)
                }
            }
        }
    }

    @ViewBuilder private var accountPane: some View {
        let accountAction = SettingsAccountAction(state: model.authState, hasInstitution: model.site != nil)
        SettingsGroup {
            if let site = model.site {
                identity(title: site.title, subtitle: site.baseURL.host(), symbol: Symbol.institution, round: false, initials: false, tinted: false) {
                    action("Change…") {
                        if accountAction == .signOut { confirmation = .institution }
                        else { changeInstitution() }
                    }
                    .accessibilityLabel("Change institution")
                    .disabled(accountAction == .none || model.isEndingSession || model.isSigningIn)
                }
                SettingsRule(inset: 62)
            }
            if case .ready(let person) = model.authState {
                let name = person.fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                identity(
                    title: name.isEmpty ? String(localized: "itslearning account") : name,
                    subtitle: String(localized: "Signed in with itslearning"), symbol: Symbol.account,
                    initials: !name.isEmpty
                ) {
                    action("Sign Out") { Task { await model.signOut() } }
                        .disabled(model.isEndingSession)
                }
            } else {
                identity(title: String(localized: "Not signed in"), symbol: Symbol.account, initials: false, tinted: false) {
                    switch accountAction {
                    case .chooseInstitution:
                        action("Choose Institution…") { openWindow(id: "main") }
                    case .signIn:
                        action("Sign In…") { model.beginSignIn() }
                            .disabled(model.isSigningIn || model.isEndingSession)
                    case .none:
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Loading account")
                    case .signOut:
                        EmptyView()
                    }
                }
            }
        }
        if accountAction == .signOut {
            SettingsGroup {
                SettingsRow(title: String(localized: "Sign out and remove local data")) {
                    action("Remove…") { confirmation = .localData }
                        .accessibilityLabel("Sign out and remove local data")
                }
            }
        }
        if let status = model.signInStatus {
            HStack(spacing: 5) {
                Image(systemName: Symbol.error)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(colors.ui.courseOverdue)
                    .accessibilityHidden(true)
                Text(status)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
        }
    }

    private func identity(
        title: String, subtitle: String? = nil, symbol: String, round: Bool = true, initials: Bool = true,
        tinted: Bool = true, @ViewBuilder control: () -> some View
    ) -> some View {
        let avatar = tinted ? colors.ui.messageAvatar(for: Avatar.tintSeed(title)) : nil
        return HStack(spacing: 12) {
            let monogram = title.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
            Group {
                if initials && !monogram.isEmpty { Text(String(monogram).localizedUppercase) }
                else { Image(systemName: symbol).symbolRenderingMode(.hierarchical) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(avatar?.ink ?? colors.ui.muted)
            .frame(width: 36, height: 36)
            .background(avatar?.fill ?? colors.ui.tint, in: RoundedRectangle(cornerRadius: round ? 18 : 10, style: .continuous))
            .accessibilityHidden(true)
            SettingsRowText(title: title, subtitle: subtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(title)
            control()
                .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 62)
    }

    private func toggleRow(
        _ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, icon: String? = nil,
        iconTint: Color? = nil, isOn: Binding<Bool>
    ) -> some View {
        let name = String(localized: title)
        return SettingsRow(title: name, subtitle: subtitle.map { String(localized: $0) }, icon: icon, iconTint: iconTint) {
            SettingsSwitch(title: name, isOn: isOn)
        }
    }

    private func action(_ title: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        SettingsButton(fill: colors.button, edge: colors.edge, action: perform) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12)
                .frame(height: 26)
        }
    }

    private func perform(_ request: SettingsConfirmation) {
        switch request {
        case .online: onlineEnabled = true
        case .briefs: Task { await model.setOnDeviceBriefs(false) }
        case .recognizedText:
            recognizesScans = false
            Task { await model.removeRecognizedSearchText() }
        case .localData: Task { await model.signOut(removeLocalData: true) }
        case .institution: changeInstitution()
        }
    }

    private func changeInstitution() {
        Task {
            await model.changeInstitution()
            if model.authState == .choosingSite { openWindow(id: "main") }
        }
    }
}

enum SettingsAccountAction: Equatable {
    case none, chooseInstitution, signIn, signOut

    init(state: AppModel.AuthState, hasInstitution: Bool) {
        switch state {
        case .launching: self = .none
        case .choosingSite: self = .chooseInstitution
        case .signingIn: self = hasInstitution ? .signIn : .chooseInstitution
        case .ready: self = .signOut
        }
    }
}

/// Fills whatever height the window has and hangs the content from its top edge, overflowing downwards when the
/// window is shorter. A plain flexible frame would centre content that is taller than the window.
private struct SettingsTopPinned: ViewModifier {
    func body(content: Content) -> some View {
        Color.clear
            .frame(width: 560)
            .overlay(alignment: .top) { content }
    }
}

/// Sizes the Settings window to its content. A pointer click on a pane button eases the window to the new pane's
/// height; keyboard changes, Reduce Motion and the first layout snap. SwiftUI would otherwise resize the window in
/// one step and shove the tab row about while the content catches up.
@MainActor final class SettingsWindowFit {
    /// How long after a pointer click a fit still eases. A pane whose content arrives a beat later (the Files
    /// pane's saved courses) then eases to its final height too, rather than easing once and snapping once.
    static let easeWindow: TimeInterval = 0.4

    weak var window: NSWindow?
    /// Set by a pointer click on a pane button; every fit within `easeWindow` of it eases, any later one snaps.
    var animatesFit = false {
        didSet { animatesUntil = animatesFit ? now().addingTimeInterval(Self.easeWindow) : .distantPast }
    }
    /// The clock and the screen's usable area, and where the new frame goes, are seams so the rule runs headless.
    var now: () -> Date = { .now }
    var visibleFrame: (NSWindow) -> NSRect? = { $0.screen?.visibleFrame }
    var place: (NSWindow, NSRect, Bool) -> Void = { window, frame, animate in
        window.setFrame(frame, display: true, animate: animate && window.isVisible)
    }
    private var animatesUntil = Date.distantPast
    private var contentHeight: CGFloat?

    func fit(toContentHeight height: CGFloat) {
        contentHeight = height
        apply()
    }

    func attach(_ window: NSWindow?) {
        guard self.window !== window else { return }
        self.window = window
        apply()
    }

    /// The frame for a window resized to `height`: the top edge stays put, then the frame is moved back onto the
    /// screen's usable area, as AppKit's own constraining would, so a taller pane never hangs off the bottom.
    static func frame(resizing frame: NSRect, toHeight height: CGFloat, within visible: NSRect?) -> NSRect {
        var next = frame
        next.origin.y += frame.height - height
        next.size.height = height
        guard let visible else { return next }
        if next.height > visible.height {
            next.origin.y = visible.maxY - next.height
        } else {
            next.origin.y = min(max(next.origin.y, visible.minY), visible.maxY - next.height)
        }
        return next
    }

    private func apply() {
        guard let window, let contentHeight else { return }
        let animate = now() < animatesUntil
        let chrome = window.frame.height - window.contentLayoutRect.height
        let target = contentHeight + chrome
        guard abs(window.frame.height - target) > 0.5 else { return }
        place(window, Self.frame(resizing: window.frame, toHeight: target, within: visibleFrame(window)), animate)
    }
}

private struct SettingsWindowReader: NSViewRepresentable {
    let fit: SettingsWindowFit

    func makeNSView(context: Context) -> NSView { Anchor(fit: fit) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        let fit: SettingsWindowFit
        init(fit: SettingsWindowFit) {
            self.fit = fit
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { fit.attach(window) }
    }
}
