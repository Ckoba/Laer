import LaerCore
import SwiftUI

/// The reply and new-message field: an attach button, the field and Send, each a separate glass
/// control floating over the conversation with nothing solid behind them.
struct NewMessagesComposer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Bindable var compose: NewMessagesCompose
    @Binding var text: String
    let placeholder: String
    /// Who gets the message, for the Send button's spoken label.
    let sendLabel: String
    var recipients: Int = 0
    var needsRecipient = false
    var draftSaveFailed = false
    let send: (Animation?) async -> Void
    /// The clicking send's animation, kept only for the run it started (its start and finish are async).
    @State private var sendAnimation: Animation?
    @FocusState private var focused: Bool

    private var canSend: Bool { compose.canSend(text: text, recipients: recipients, needsRecipient: needsRecipient) }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        VStack(alignment: .leading, spacing: 8) {
            if !compose.attachments.files.isEmpty || compose.attachments.isLoading {
                files(tokens)
                    .transition(.opacity.combined(with: .scale(0.92, anchor: .leading)))
            }
            if let error = compose.attachments.error { note(error, tokens) }
            if case .failed(let message) = compose.action.phase { note(message, tokens) }
            if draftSaveFailed { note(String(localized: "The draft couldn’t be saved on this Mac."), tokens) }
            HStack(alignment: .bottom, spacing: 8) {
                NewHomeButton(radius: 19, pressScale: 0.97, action: pickAttachment) {
                    Image(systemName: Symbol.attach).font(.system(size: 16)).foregroundStyle(tokens.muted).frame(width: 38, height: 38)
                }
                .newMessagesGlass(Circle())
                .disabled(compose.action.isRunning || compose.attachments.isLoading)
                .help("Attach files")
                .accessibilityLabel("Attach files")

                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(NewUITokens.font(.content))
                    .lineLimit(1...6)
                    .focused($focused)
                    .focusEffectDisabled()
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .newMessagesGlass(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    .onTapGesture { focused = true }
                    .disabled(compose.action.isRunning)
                    .accessibilityLabel(placeholder)

                sendButton(tokens)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private func sendButton(_ tokens: NewUITokens) -> some View {
        let enabled = canSend || compose.action.isRunning
        return NewHomeButton(radius: 19, pressScale: 0.94, action: startSend) {
            Group {
                if compose.action.isRunning {
                    ProgressView().controlSize(.small).tint(tokens.sentInk)
                        .transition(.opacity.combined(with: .scale(0.9)))
                } else {
                    Image(systemName: Symbol.send).font(.system(size: 16, weight: .semibold))
                        .transition(.opacity.combined(with: .scale(0.9)))
                }
            }
            .frame(width: 38, height: 38)
            .foregroundStyle(enabled ? tokens.sentInk : tokens.muted)
        }
        .background(enabled ? tokens.sentBubble : .clear, in: Circle())
        .newMessagesGlass(Circle())
        .animation(reduceMotion ? nil : sendAnimation, value: compose.action.isRunning)
        .onChange(of: compose.action.isRunning) { _, running in if !running { sendAnimation = nil } }
        .disabled(!canSend)
        .keyboardShortcut(.return, modifiers: .command)
        .help("Send (⌘↩)")
        .accessibilityLabel(canSend ? Text("Send to \(sendLabel)") : Text("Send"))
        .accessibilityValue(compose.action.isRunning ? Text("Sending") : Text(""))
    }

    private func files(_ tokens: NewUITokens) -> some View {
        HStack(spacing: 6) {
            ForEach(compose.attachments.files) { file in
                HStack(spacing: 7) {
                    Image(systemName: Symbol.file(fileName: file.name))
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 13))
                        .foregroundStyle(tokens.fileKindColor(fileName: file.name))
                        .accessibilityHidden(true)
                    Text(NewMessagesText.attachmentTitle(file.name)).font(NewUITokens.font(.secondary, .medium)).lineLimit(1)
                        .truncationMode(.middle)
                    Text(Int64(file.data.count).formatted(.byteCount(style: .file)))
                        .font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                    NewHomeButton(radius: 11, action: { removeAttachment(file.id) }) {
                        Image(systemName: Symbol.close).font(.system(size: 9, weight: .bold)).foregroundStyle(tokens.muted)
                            .frame(width: 22, height: 22)
                    }
                    .disabled(compose.attachments.isLoading || compose.action.isRunning)
                    .accessibilityLabel("Remove \(file.name)")
                }
                .padding(.leading, 10).padding(.trailing, 3)
                .frame(height: 30)
                .newMessagesGlass(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .transition(.opacity.combined(with: .scale(0.92)))
            }
            if compose.attachments.isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Reading attachments…").font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                }
                .padding(.horizontal, 10).frame(height: 30)
                .newMessagesGlass(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.leading, 46)
    }

    private func startSend() {
        let pointer = NewHomeInput.isPointer
        sendAnimation = NewHomeInput.pointerAnimation(
            .spring(duration: 0.2, bounce: 0.15), pointer: pointer, reduceMotion: reduceMotion
        )
        let transcriptAnimation = NewHomeInput.pointerAnimation(
            .spring(duration: 0.35, bounce: 0.15), pointer: pointer, reduceMotion: reduceMotion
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
        HStack(spacing: 5) {
            Image(systemName: Symbol.error)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tokens.courseOverdue)
                .accessibilityHidden(true)
            Text(text)
        }
        .font(NewUITokens.font(.secondary))
        .padding(.horizontal, 11).padding(.vertical, 5)
        .newMessagesGlass(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .padding(.leading, 46)
    }
}
