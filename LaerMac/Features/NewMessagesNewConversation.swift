import LaerCore
import SwiftUI

/// Starting a conversation: choose people, write, send. Recipients come from the site's people
/// search, which returns at most 100, so it runs as the person types.
struct NewMessagesNewConversation: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.messagesAreNarrow) private var narrow
    @State private var query = ""
    @State private var confirmsDiscard = false
    @State private var recipientSearch = RecipientSearch()
    @State private var highlighted = 0
    @State private var keyboard = MessageKeyboard()
    @FocusState private var toFocused: Bool
    let draft: NewMessageDraft
    let back: (() -> Void)?
    var takesKeyboard = true
    /// Leaves the message unsent; it waits in the list.
    let onClose: () -> Void
    /// Reads the list again while the message still shows as being sent, so its conversation can take its place.
    var settling: () async -> Void = {}
    /// The conversation it started, and whether its reply field may take the keyboard: not from someone typing elsewhere.
    let onSent: (Int, Bool) -> Void

    private var compose: NewMessagesCompose { draft.compose }
    private var recipients: [Recipient] { draft.recipients }

    private var edge: CGFloat { narrow ? 0 : Space.pageEdge }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var choices: [Recipient] { recipientSearch.matches(query).filter { r in !recipients.contains { $0.id == r.id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s8) {
                if let back {
                    NewMessagesBackButton(action: back)
                }
                Text("New message").font(NewUITokens.font(.subheading, .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if draft.hasContent {
                    NewMessagesDiscardButton { confirmsDiscard = true }
                        .disabled(compose.action.isRunning || compose.attachments.isLoading)
                        .help("Clear this message, its people and files")
                }
                NewHomeButton(radius: Radius.m, action: onClose) {
                    Image(systemName: Symbol.close).font(.system(size: GlyphSize.control, weight: .medium)).foregroundStyle(tokens.muted)
                        .frame(width: Size.control, height: Size.control)
                }
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .accessibilityLabel("Close new message")
            }
            .padding(.horizontal, edge)
            .frame(height: NewMessagesBackButton.barHeight)
            toField
                .padding(.horizontal, edge)
                .padding(.top, Space.s12)
                .overlay(alignment: .topLeading) { suggestions.padding(.top, 56).padding(.horizontal, edge) }
                .zIndex(1)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            NewMessagesComposer(
                compose: compose, text: Bindable(draft).text, placeholder: String(localized: "Message"),
                sendLabel: recipients.compactMap(\.label).formatted(.list(type: .and)),
                recipients: recipients.count, draftSaveFailed: model.account?.drafts.newMessageSaveFailed == true,
                missingFiles: compose.attachments.missing, pageKeyboard: keyboard
            ) { _ in await send() }
        }
        .task(id: query) {
            if await recipientSearch.run(for: query, using: model) { highlighted = 0 }
        }
        .onChange(of: query) { highlighted = 0 }
        // Also when asked for again while it is open. As it appears, the window has not taken the field in yet and gives
        // the keyboard to the first field it knows, the list's Search; so To asks once the window has it.
        .task(id: navigation.newMessageRequests) {
            guard takesKeyboard else { return }
            toFocused = false
            await Task.yield()
            toFocused = true
        }
        // Kept like a reply: after a pause in typing and on leaving.
        .onChange(of: draft.saved) { model.account?.drafts.flushSoon() }
        .onDisappear { model.account?.drafts.flush() }
        .confirmationDialog("Discard this new message?", isPresented: $confirmsDiscard) {
            Button("Discard", role: .destructive) {
                draft.reset()
                onClose()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Its text, people and files will be lost.")
        }
    }

    private var toField: some View {
        FlowTokens {
            Text("To").font(NewUITokens.font(.body)).foregroundStyle(tokens.muted).padding(.trailing, Space.s4).frame(height: Size.controlSmall)
            ForEach(recipients) { person in
                HStack(spacing: Space.s2) {
                    Text(person.label ?? String(localized: "Unknown name")).font(NewUITokens.font(.control, .medium)).lineLimit(1)
                    NewHomeButton(radius: Radius.m, action: {
                        NewHomeInput.animate(chipAnimation) { draft.remove(person) }
                    }) {
                        Image(systemName: Symbol.close).font(.system(size: GlyphSize.micro, weight: .medium)).foregroundStyle(tokens.muted)
                            .frame(width: Size.controlSmall, height: Size.controlSmall)
                    }
                    .disabled(compose.action.isRunning)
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
                // Not onMoveCommand: a field being typed in keeps the arrows, so it never came.
                .onKeyPress(.downArrow) { highlight(1) }
                .onKeyPress(.upArrow) { highlight(-1) }
                // Only once this very text is answered: until then a better match may be on its way.
                .onSubmit { if recipientSearch.hasAnswered(query), choices.indices.contains(highlighted) { add(choices[highlighted]) } }
            if recipientSearch.state.phase == .loading { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, Space.s12).padding(.vertical, Space.s6)
        .frame(maxWidth: .infinity, minHeight: Size.controlFloating, alignment: .leading)
        .background(tokens.tint, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.m, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .onTapGesture { toFocused = true }
    }

    /// Matches float under the field; they never push it.
    @ViewBuilder private var suggestions: some View {
        let shown = choices
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if compose.action.isRunning {
            EmptyView()
        } else if !shown.isEmpty {
            ScrollViewReader { scroller in ScrollView {
                VStack(spacing: 1) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, person in
                        NewHomeButton(selected: index == highlighted, radius: 8, action: { add(person) }) {
                            HStack(spacing: 10) {
                                Avatar(name: person.label, size: 28,
                                       colors: tokens.messageAvatar(for: model.personColor(person.label)))
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(person.label ?? String(localized: "Unknown name")).font(NewUITokens.font(.menu, .medium)).lineLimit(1)
                                    if let detail = [person.role, person.organization].compactMap({ $0 }).filter({ !$0.isEmpty })
                                        .joined(separator: " · ").nonEmpty {
                                        Text(detail).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.floatingRowSecondary).lineLimit(1)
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
            .onChange(of: highlighted) { _, index in
                if shown.indices.contains(index) { scroller.scrollTo(shown[index].id) }
            } }
            .frame(maxWidth: 380).frame(height: min(300, CGFloat(shown.count) * 42 + 12))
            .floatingSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), depth: .panel)
            .transition(.opacity.combined(with: .scale(0.97, anchor: .topLeading)))
        } else if case .failed(let message) = recipientSearch.state.phase {
            Text(message).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                .padding(10).floatingSurface(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if trimmed.count >= 2, recipientSearch.state.phase == .idle, recipientSearch.hasAnswered(query) {
            Text("No one matches").font(NewUITokens.font(.menu)).foregroundStyle(tokens.muted)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .floatingSurface(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var chipAnimation: Animation? {
        NewHomeInput.pointerAnimation(
            Motion.pop, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
    }

    private func highlight(_ step: Int) -> KeyPress.Result {
        guard !choices.isEmpty else { return .ignored }
        highlighted = min(max(highlighted + step, 0), choices.count - 1)
        return .handled
    }

    private func add(_ person: Recipient) {
        model.account?.people.meet([person.label])
        NewHomeInput.animate(chipAnimation) {
            draft.add(person)
            query = ""
            recipientSearch.clear()
            highlighted = 0
            toFocused = true
        }
    }

    private func send() async {
        if let threadId = await draft.send(using: model, settling: settling) { onSent(threadId, !keyboard.isElsewhere) }
    }
}

/// Views that wrap onto the next line, like the To field of any mail app.
struct FlowTokens: Layout {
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
