import LaerCore
import SwiftUI

/// The trailing control shared by Resources, Plans, and announcement attachments.
struct NewFileSaveActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var focused = false
    @State private var confirmsRemoval = false

    static let width: CGFloat = 50

    /// Whether a row has the control, and so its width. A row that is only measured asks too.
    static func isOffered(for resource: Resource, isSaved: Bool, model: AppModel) -> Bool {
        model.account?.files.saving[resource.id] != nil || isSaved || model.account?.files.canSaveOffline(resource) == true
    }

    let resource: Resource
    let showsHoverActions: Bool
    /// Set by a row that already looked for the file on disk, so the check is not made again.
    var isSaved: Bool?
    /// Draws the control only while the pointer is over the row, it holds keyboard focus or it asks to remove a
    /// saved copy, so a long list does not carry a hidden drawn button (hover tracking, tooltip) per row. A
    /// bare keyboard stop stays in every row, so Tab and Shift-Tab reach the control from either side.
    var drawsOnHover = false
    /// One small place: the file's state, and on hover what can be done about it.
    var isCompact = false

    /// Tells VoiceOver whose button it is: every row has one of the same name.
    private var fileName: String { NewMaterialFileRow.displayName(resource.title) }

    private var controlSize: CGSize {
        isCompact ? CGSize(width: NewCoursePlanLook.slot, height: NewCoursePlanLook.slot) : CGSize(width: Size.control, height: Size.controlSmall)
    }

    var body: some View {
        if isCompact { compact } else { row }
    }

    @ViewBuilder private var compact: some View {
        let saving = model.account?.files.saving[resource.id] != nil
        let saved = isSaved ?? (model.account?.files.localFileURL(for: resource.id) != nil)
        let failure = if case .failed(let reason) = model.account?.files.states[resource.id] { reason } else { nil as String? }
        let isActive = showsHoverActions || focused || confirmsRemoval
        if Self.isOffered(for: resource, isSaved: saved, model: model) || model.account?.files.states[resource.id] == .downloading {
            ZStack {
                if saving {
                    if isActive { control(Symbol.stop, "Stop saving") { model.account?.files.stopFileSave(resource) } }
                    else { ProgressView().controlSize(.mini).accessibilityLabel("Saving") }
                } else if model.account?.files.states[resource.id] == .downloading {
                    ProgressView().controlSize(.mini).accessibilityLabel("Downloading")
                } else {
                    keyStop(saved: saved, failure: failure)
                    if isActive {
                        control(saved: saved, failure: failure, takesFocus: false)
                    } else if let failure, !saved {
                        Image(systemName: Symbol.error)
                            .font(.system(size: GlyphSize.micro))
                            .foregroundStyle(NewUITokens(scheme: scheme).courseOverdue)
                            .help(failure)
                            .accessibilityLabel(failure)
                    } else if saved {
                        Image(systemName: Symbol.saved)
                            .font(.system(size: GlyphSize.micro))
                            .foregroundStyle(NewUITokens(scheme: scheme).muted)
                            .accessibilityLabel("Saved")
                    }
                }
            }
            .frame(width: controlSize.width, height: controlSize.height)
        }
    }

    @ViewBuilder private var row: some View {
        let saving = model.account?.files.saving[resource.id] != nil
        let saved = isSaved ?? (model.account?.files.localFileURL(for: resource.id) != nil)
        let failure = if case .failed(let reason) = model.account?.files.states[resource.id] { reason } else { nil as String? }
        if Self.isOffered(for: resource, isSaved: saved, model: model) {
            HStack(spacing: 0) {
                if saving {
                    ProgressView().controlSize(.mini)
                        .accessibilityLabel("Saving")
                        .frame(width: 20)
                    control(Symbol.stop, "Stop saving") { model.account?.files.stopFileSave(resource) }
                } else {
                    if let failure, !saved {
                        Image(systemName: Symbol.error)
                            .foregroundStyle(NewUITokens(scheme: scheme).courseOverdue)
                            .help(failure)
                            .accessibilityLabel(failure)
                            .frame(width: 20)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if drawsOnHover {
                        ZStack {
                            keyStop(saved: saved, failure: failure)
                            if showsHoverActions || focused || confirmsRemoval {
                                control(saved: saved, failure: failure, takesFocus: false)
                            }
                        }
                        .frame(width: Size.control, height: Size.controlSmall)
                    } else {
                        control(saved: saved, failure: failure)
                            .opacity(showsHoverActions || focused || confirmsRemoval ? 1 : 0)
                            .frame(width: Size.control, height: Size.controlSmall)
                    }
                }
            }
            .frame(width: Self.width)
        }
    }

    /// The keyboard's way to the control in a row that draws it only on hover: a bare button with nothing to
    /// track or draw. The drawn control shows over it while it holds focus.
    private func keyStop(saved: Bool, failure: String?) -> some View {
        let label: LocalizedStringKey = saved ? "Remove saved copy" : failure == nil ? "Save" : "Retry save"
        let action = { if saved { confirmsRemoval = true } else { model.account?.files.startFileSave(resource) } }
        // Reached by Tab only with keyboard navigation on, as a button is.
        return Color.clear.frame(width: controlSize.width, height: controlSize.height)
            .background { KeyboardFocusWatch(isFocused: $focused) }
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .onKeyPress(keys: [.space, .return]) { _ in
                action()
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(Text(label))
            .accessibilityValue(fileName)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    /// `takesFocus` false: drawn over a key stop, which holds the focus and speaks for it.
    @ViewBuilder private func control(saved: Bool, failure: String?, takesFocus: Bool = true) -> some View {
        if saved {
            // The dialog hangs on the saved rows' control only: every dialog in a long list is
            // gathered again whenever the list moves.
            control(Symbol.trash, "Remove saved copy", takesFocus: takesFocus) { confirmsRemoval = true }
                .confirmationDialog("Remove saved copy?", isPresented: $confirmsRemoval) {
                    Button("Remove saved copy", role: .destructive) {
                        Task { await model.account?.files.removeSavedFile(resource) }
                    }
                }
        } else {
            control(failure == nil ? Symbol.save : Symbol.refresh,
                    failure == nil ? "Save" : "Retry save", takesFocus: takesFocus) { model.account?.files.startFileSave(resource) }
        }
    }

    @ViewBuilder
    private func control(_ symbol: String, _ label: LocalizedStringKey, takesFocus: Bool = true, action: @escaping () -> Void) -> some View {
        let _ = NewCourseRenders.note(.saveControl)
        let button = NewHomeButton(keyboardFocused: focused, action: action) {
            Image(systemName: symbol)
                .font(.system(size: isCompact ? GlyphSize.micro : GlyphSize.control, weight: .medium))
                .frame(width: controlSize.width, height: controlSize.height)
                .background { if takesFocus { KeyboardFocusWatch(isFocused: $focused) } }
        }
        .help(Text(label))
        if takesFocus {
            button.accessibilityLabel(Text(label)).accessibilityValue(fileName)
        } else {
            button.focusable(false).accessibilityHidden(true)
        }
    }

    struct MenuItems: View {
        @Environment(AppModel.self) private var model
        let resource: Resource
        var separated = true
        /// Set by a row that already looked for the file on disk, so the check is not made again.
        var isSaved: Bool?

        var body: some View {
            if model.account?.files.saving[resource.id] != nil {
                if separated { Divider() }
                Button("Stop saving") { model.account?.files.stopFileSave(resource) }
            } else if isSaved ?? (model.account?.files.localFileURL(for: resource.id) != nil) {
                if separated { Divider() }
                Button("Remove saved copy", role: .destructive) {
                    Task { await model.account?.files.removeSavedFile(resource) }
                }
            } else if model.account?.files.canSaveOffline(resource) == true {
                if separated { Divider() }
                Button("Save") { model.account?.files.startFileSave(resource) }
            }
        }
    }
}
