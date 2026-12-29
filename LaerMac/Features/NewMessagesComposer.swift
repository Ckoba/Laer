import LaerCore
import SwiftUI

/// The reply and new-message field: an attach button, the field and Send, each a separate floating
/// control floating over the conversation with nothing solid behind them.
struct NewMessagesComposer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.messagesAreNarrow) private var narrow
    @Bindable var compose: NewMessagesCompose
    @Binding var text: String
    let placeholder: String
    /// Who gets the message, for the Send button's spoken label.
    let sendLabel: String
    /// How many people a new message is for; nil in a reply.
    var recipients: Int?
    var draftSaveFailed = false
    /// Files the draft had before Laer quit, which are not kept.
    var missingFiles: [String] = []
    var focusesOnAppear = false
    /// Given by a page that asks where the keyboard went.
    var pageKeyboard: MessageKeyboard?
    let send: (Animation?) async -> Void
    /// The clicking send's animation, kept only for the run it started (its start and finish are async).
    @State private var sendAnimation: Animation?
    @State private var ownKeyboard = MessageKeyboard()
    @FocusState private var focused: Bool

    private var keyboard: MessageKeyboard { pageKeyboard ?? ownKeyboard }
    private var canSend: Bool { compose.canSend(text: text, recipients: recipients) }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        VStack(alignment: .leading, spacing: 8) {
            if !compose.attachments.files.isEmpty || compose.attachments.isLoading {
                files(tokens)
                    .transition(.opacity.combined(with: .scale(0.92, anchor: .leading)))
            }
            if let error = compose.attachments.error { note(error, tokens) }
            if case .failed(let message) = compose.action.phase { note(message, tokens) }
            if !missingFiles.isEmpty {
                note(String(localized: "Attach again before sending: \(missingFiles.formatted(.list(type: .and)))"), tokens)
            }
            if draftSaveFailed { note(String(localized: "The draft couldn’t be saved on this Mac."), tokens) }
            HStack(alignment: .bottom, spacing: Space.s8) {
                NewHomeButton(shaped: true, radius: Size.controlFloating / 2, pressScale: 0.97, action: pickAttachment) {
                    Image(systemName: Symbol.attach).font(.system(size: GlyphSize.row)).foregroundStyle(tokens.muted)
                        .frame(width: Size.controlFloating, height: Size.controlFloating)
                }
                .floatingSurface(in: Circle())
                .disabled(compose.action.isRunning || compose.attachments.isLoading)
                .help("Attach files")
                .accessibilityLabel("Attach files")

                TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(tokens.muted), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(NewUITokens.font(.body))
                    .lineLimit(1...6)
                    .focused($focused)
                    .onAppear { if focusesOnAppear { Task { focused = true } } }
                    .messageReturnKeys(keyboard, isSending: compose.action.isRunning, canSend: { canSend }, send: startSend)
                    .focusEffectDisabled()
                    .padding(.horizontal, narrow ? Space.s12 : Space.s16)
                    .padding(.vertical, Space.s8)
                    .frame(maxWidth: .infinity, minHeight: Size.controlFloating, alignment: .leading)
                    .floatingSurface(in: RoundedRectangle(cornerRadius: Size.controlFloating / 2, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: Size.controlFloating / 2, style: .continuous))
                    .onTapGesture { focused = true }
                    .disabled(compose.action.isRunning)
                    .accessibilityLabel(placeholder)

                sendButton(tokens)
            }
        }
        .padding(.horizontal, narrow ? 0 : Space.pageEdge)
        .padding(.bottom, Space.s16)
    }

    private func sendButton(_ tokens: NewUITokens) -> some View {
        let enabled = canSend || compose.action.isRunning
        return NewHomeButton(shaped: true, radius: Size.controlFloating / 2, pressScale: 0.94, action: startSend) {
            Group {
                if compose.action.isRunning {
                    ProgressView().controlSize(.small).tint(tokens.sentInk)
                        .transition(.opacity.combined(with: .scale(0.9)))
                } else {
                    Image(systemName: Symbol.send).font(.system(size: GlyphSize.row, weight: .semibold))
                        .transition(.opacity.combined(with: .scale(0.9)))
                }
            }
            .frame(width: Size.controlFloating, height: Size.controlFloating)
            .foregroundStyle(enabled ? tokens.sentInk : Color.disabledLabel)
        }
        .background(enabled ? tokens.sentBubble : .clear, in: Circle())
        .floatingSurface(in: Circle())
        .animation(reduceMotion ? nil : sendAnimation, value: compose.action.isRunning)
        .onChange(of: compose.action.isRunning) { _, running in if !running { sendAnimation = nil } }
        .disabled(!canSend)
        .help("Send (↩)")
        .accessibilityLabel(canSend ? Text("Send to \(sendLabel)") : Text("Send"))
        .accessibilityValue(compose.action.isRunning ? Text("Sending") : Text(""))
    }

    private func files(_ tokens: NewUITokens) -> some View {
        // Under each other where two do not fit beside each other.
        let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s6)) : AnyLayout(HStackLayout(spacing: Space.s6))
        return layout {
            ForEach(compose.attachments.files) { file in
                HStack(spacing: Space.s6) {
                    Image(systemName: Symbol.file(fileName: file.name))
                        .font(.system(size: GlyphSize.control))
                        .foregroundStyle(tokens.fileKindColor(fileName: file.name))
                        .accessibilityHidden(true)
                    Text(NewMaterialFileRow.displayName(file.name)).font(NewUITokens.font(.caption, .medium)).lineLimit(1)
                        .truncationMode(.middle)
                    Text(Int64(file.data.count).formatted(.byteCount(style: .file)))
                        .font(NewUITokens.font(.caption)).foregroundStyle(tokens.muted)
                    NewHomeButton(radius: Radius.m, action: { removeAttachment(file.id) }) {
                        Image(systemName: Symbol.close).font(.system(size: GlyphSize.micro, weight: .semibold)).foregroundStyle(tokens.muted)
                            .frame(width: Size.controlSmall, height: Size.controlSmall)
                    }
                    .disabled(compose.attachments.isLoading || compose.action.isRunning)
                    .accessibilityLabel("Remove \(file.name)")
                }
                .padding(.leading, Space.s8).padding(.trailing, Space.s2)
                .frame(height: Size.control)
                .floatingSurface(in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
                .transition(.opacity.combined(with: .scale(0.92)))
            }
            if compose.attachments.isLoading {
                HStack(spacing: Space.s6) {
                    ProgressView().controlSize(.mini)
                    Text("Reading attachments…").font(NewUITokens.font(.caption)).foregroundStyle(tokens.muted)
                }
                .padding(.horizontal, Space.s8).frame(height: Size.control)
                .floatingSurface(in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
            }
        }
        .padding(.leading, narrow ? 0 : Size.controlFloating + Space.s8)
    }

    private func startSend() {
        keyboard.willSend()
        let pointer = NewHomeInput.isPointer
        sendAnimation = NewHomeInput.pointerAnimation(
            Motion.pop, pointer: pointer, reduceMotion: reduceMotion
        )
        let transcriptAnimation = NewHomeInput.pointerAnimation(
            Motion.sent, pointer: pointer, reduceMotion: reduceMotion
        )
        Task { await send(transcriptAnimation) }
    }

    private func pickAttachment() {
        let animation = NewHomeInput.pointerAnimation(Motion.base, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
        Task { await compose.attachments.pick(animation: animation) }
    }

    private func removeAttachment(_ id: UUID) {
        let animation = NewHomeInput.pointerAnimation(Motion.fast, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation) { compose.attachments.remove(id) }
    }

    private func note(_ text: String, _ tokens: NewUITokens) -> some View {
        HStack(spacing: Space.s4) {
            Image(systemName: Symbol.error)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tokens.courseOverdue)
                .accessibilityHidden(true)
            Text(text)
        }
        .font(NewUITokens.font(.caption))
        .padding(.horizontal, Space.s12).padding(.vertical, Space.s4)
        .floatingSurface(in: RoundedRectangle(cornerRadius: Radius.popover, style: .continuous))
        .padding(.leading, narrow ? 0 : Size.controlFloating + Space.s8)
    }
}
