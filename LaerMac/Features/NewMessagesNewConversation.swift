import LaerCore
import SwiftUI

/// Starting a conversation: choose people, write, send. Recipients come from the site's people
/// search, which returns at most 100, so it runs as the person types.
struct NewMessagesNewConversation: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var recipientSearch = RecipientSearch()
    @State private var highlighted = 0
    @FocusState private var toFocused: Bool
    let draft: NewMessageDraft
    let back: (() -> Void)?
    let onClose: () -> Void
    let onSent: (Int) async -> Void

    private var compose: NewMessagesCompose { draft.compose }
    private var recipients: [Recipient] {
        get { draft.recipients }
        nonmutating set { draft.recipients = newValue }
    }

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var choices: [Recipient] { recipientSearch.results.filter { r in !recipients.contains { $0.id == r.id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s8) {
                if let back {
                    NewMessagesBackButton(action: back)
                }
                Text("New message").font(NewUITokens.font(.subheading, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                NewHomeButton(radius: Radius.m, action: onClose) {
                    Image(systemName: Symbol.close).font(.system(size: GlyphSize.control, weight: .medium)).foregroundStyle(tokens.muted)
                        .frame(width: Size.control, height: Size.control)
                }
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .accessibilityLabel("Close new message")
            }
            .padding(.horizontal, Space.pageEdge)
            .frame(height: NewMessagesBackButton.barHeight)
            toField
                .padding(.horizontal, Space.pageEdge)
                .padding(.top, Space.s12)
                .overlay(alignment: .topLeading) { suggestions.padding(.top, 56).padding(.leading, Space.pageEdge) }
                .zIndex(1)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            NewMessagesComposer(
                compose: compose, text: Bindable(draft).text, placeholder: String(localized: "Message"),
                sendLabel: recipients.compactMap(\.label).formatted(.list(type: .and)),
                recipients: recipients.count, needsRecipient: true
            ) { _ in await send() }
        }
        .task(id: query) {
            if await recipientSearch.run(for: query, using: model) { highlighted = 0 }
        }
        .onAppear { toFocused = true }
        .unsentDraft(draft.hasContent)
    }

    private var toField: some View {
        FlowTokens {
            Text("To").font(NewUITokens.font(.body)).foregroundStyle(tokens.muted).padding(.trailing, Space.s4).frame(height: Size.controlSmall)
            ForEach(recipients) { person in
                HStack(spacing: Space.s2) {
                    Text(person.label ?? String(localized: "Unknown name")).font(NewUITokens.font(.control, .medium)).lineLimit(1)
                    NewHomeButton(radius: Radius.m, action: {
                        NewHomeInput.animate(chipAnimation) { recipients.removeAll { $0.id == person.id } }
                    }) {
                        Image(systemName: Symbol.close).font(.system(size: GlyphSize.micro, weight: .medium)).foregroundStyle(tokens.muted)
                            .frame(width: Size.controlSmall, height: Size.controlSmall)
                    }
                    .accessibilityLabel("Remove \(person.label ?? String(localized: "recipient"))")
                }
                .padding(.leading, Space.s8).padding(.trailing, Space.s2)
                .frame(height: Size.controlSmall)
                .background(tokens.card, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5) }
                .transition(.opacity.combined(with: .scale(0.92)))
            }
            // No prompt: one in the label's own grey read as a name already typed after "To". The caret and the
            // "To" label say what the field wants, as in any mail app.
            TextField("", text: $query)
                .textFieldStyle(.plain)
                .font(NewUITokens.font(.body))
                .focused($toFocused)
                .focusEffectDisabled()
                .frame(minWidth: 90, minHeight: Size.controlSmall)
                .disabled(compose.action.isRunning)
                .accessibilityLabel("To")
                .onMoveCommand { direction in
                    guard !choices.isEmpty else { return }
                    if direction == .down { highlighted = min(highlighted + 1, choices.count - 1) }
                    if direction == .up { highlighted = max(highlighted - 1, 0) }
                }
                .onSubmit { if choices.indices.contains(highlighted) { add(choices[highlighted]) } }
            if recipientSearch.state.phase == .loading { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, Space.s12).padding(.vertical, Space.s6)
        .frame(maxWidth: .infinity, minHeight: Size.controlGlass, alignment: .leading)
        .background(tokens.tint, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.m, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .onTapGesture { toFocused = true }
    }

    /// Matches float under the field; they never push it.
    @ViewBuilder private var suggestions: some View {
        let shown = choices
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shown.isEmpty {
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, person in
                        NewHomeButton(selected: index == highlighted, radius: 8, action: { add(person) }) {
                            HStack(spacing: 10) {
                                Avatar(name: person.label, size: 28,
                                       colors: tokens.messageAvatar(for: Avatar.tintSeed(person.label)))
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(person.label ?? String(localized: "Unknown name")).font(NewUITokens.font(.menu, .medium)).lineLimit(1)
                                    if let detail = [person.role, person.organization].compactMap({ $0 }).filter({ !$0.isEmpty })
                                        .joined(separator: " · ").nonEmpty {
                                        Text(detail).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(6)
            }
            .frame(width: 380, height: min(300, CGFloat(shown.count) * 42 + 12))
            .newMessagesGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 8)
            .transition(.opacity.combined(with: .scale(0.97, anchor: .topLeading)))
        } else if case .failed(let message) = recipientSearch.state.phase {
            Text(message).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                .padding(10).newMessagesGlass(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if trimmed.count >= 2, recipientSearch.state.phase == .idle, recipientSearch.state.lastSuccess != nil {
            Text("No one matches").font(NewUITokens.font(.menu)).foregroundStyle(tokens.muted)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .newMessagesGlass(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var chipAnimation: Animation? {
        NewHomeInput.pointerAnimation(
            Motion.pop, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
    }

    private func add(_ person: Recipient) {
        NewHomeInput.animate(chipAnimation) {
            recipients.append(person)
            query = ""
            recipientSearch.clear()
            highlighted = 0
            toFocused = true
        }
    }

    private func send() async {
        let ids = recipients.map(\.recipientId)
        guard let threadId = await compose.sendNew(text: draft.text, to: ids, using: model) else { return }
        draft.text = ""
        draft.recipients = []
        await onSent(threadId)
    }
}

/// Tokens that wrap onto the next line, like the To field of any mail app.
private struct FlowTokens: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 600, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(bounds.width, subviews)
        for (subview, point) in zip(subviews, result.points) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), points)
    }
}
