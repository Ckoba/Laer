import LaerCore
import SwiftUI

/// The redesigned Messages page: the list and conversation share the canvas.
/// At half screen the conversation replaces the list.
struct NewMessagesView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @State private var loader = ConversationLoader()
    @State private var query = ""
    @State private var unreadOnly = false
    /// The conversation being read stays in the unread filter until the person leaves it.
    @State private var keptID: Int?
    @State private var composingNew = false
    @State private var newDraft = NewMessageDraft()
    /// What the person tried to do while an unsent new message was open; asked about before it goes.
    @State private var pendingLeave: (() -> Void)?
    @State private var searchThread: MessageThread?
    @State private var searchSession: CollectionSession?
    @FocusState private var listFocused: Bool

    private static let singleColumnBelow: CGFloat = 700

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var session: CollectionSession { CollectionSession(model) }
    private var records: [MessageThread] { loader.session == session ? loader.records : [] }
    private var state: CollectionState { loader.session == session ? loader.state : CollectionState() }
    private var selectedID: Int? { navigation.selectedThread }
    private var me: Int? {
        if case .ready(let person) = model.authState { return person.personId }
        return nil
    }

    private var visible: [MessageThread] {
        NewMessagesText.visible(records, query: query, unreadOnly: unreadOnly, keeping: keptID, me: me, locale: locale)
    }

    private var selectedThread: MessageThread? {
        records.first { $0.threadId == selectedID }
            ?? (searchSession == session ? searchThread.flatMap { $0.threadId == selectedID ? $0 : nil } : nil)
    }

    private var showsConversation: Bool { composingNew || selectedID != nil }

    var body: some View {
        GeometryReader { proxy in
            let single = proxy.size.width < Self.singleColumnBelow
            Group {
                if single {
                    ZStack {
                        if showsConversation {
                            conversation(single: true).transition(.move(edge: .trailing))
                        } else {
                            list.transition(.move(edge: .leading))
                        }
                    }
                    .clipped()
                } else {
                    HStack(alignment: .top, spacing: 16) {
                        list.frame(width: min(350, max(236, proxy.size.width * 0.32)))
                        conversation(single: false)
                    }
                }
            }
            .padding(.horizontal, single ? 16 : NewUITokens.inset)
            .padding(.top, single ? 16 : 20)
            .padding(.bottom, single ? 16 : NewUITokens.inset)
        }
        .background(tokens.updatesCanvas)
        .foregroundStyle(tokens.text)
        .tint(tokens.text)
        .navigationTitle("Messages")
        .accessibilityIdentifier("messages.redesigned")
        .task(id: session) { await loader.load(using: model) }
        .task(id: SearchRequest(target: navigation.searchTarget?.id, session: session)) { await openSearchTarget() }
        .onChange(of: selectedID) { _, id in
            if unreadOnly, let id { keptID = id } else if id == nil { keptID = nil }
        }
        .refreshAction { await refresh() }
        .confirmationDialog("Discard this new message?", isPresented: pendingLeaveShown) {
            Button("Discard", role: .destructive) {
                let leave = pendingLeave
                pendingLeave = nil
                newDraft.reset()
                leave?()
            }
            Button("Keep Editing", role: .cancel) { pendingLeave = nil }
        } message: {
            Text("Its text, people and files will be lost.")
        }
        .background {
            Button("New message") { startNew() }
                .keyboardShortcut("n", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
                .disabled(!ParityGate.writes)
        }
    }

    private var pendingLeaveShown: Binding<Bool> {
        Binding(get: { pendingLeave != nil }, set: { if !$0 { pendingLeave = nil } })
    }

    private struct SearchRequest: Equatable {
        var target: String?
        var session: CollectionSession
    }

    private func refresh() async {
        await loader.refresh(using: model)
        await model.refreshUnreadThreadCount()
    }

    private func startNew() {
        guard ParityGate.writes else { return }
        navigateConversation {
            composingNew = true
            navigation.selectThread(nil)
        }
    }

    /// Runs `leave`, after asking when it would drop an unsent new message.
    private func leavingNew(_ leave: @escaping () -> Void) {
        if composingNew, newDraft.hasContent, !newDraft.compose.action.isRunning {
            pendingLeave = leave
        } else {
            if composingNew { newDraft.reset() }
            leave()
        }
    }

    private func select(_ id: Int) {
        leavingNew {
            navigateConversation {
                composingNew = false
                navigation.selectThread(id)
            }
        }
    }

    private func navigateConversation(_ change: () -> Void) {
        let animation = NewHomeInput.pointerAnimation(
            .spring(duration: 0.28, bounce: 0), pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
        NewHomeInput.animate(animation, change)
    }

    private func openSearchTarget() async {
        guard case .thread(let id) = navigation.searchTarget?.destination else { return }
        let session = session
        let thread = await model.savedSearchThread(id: id, session: session)
        guard session.isCurrent(model), case .thread(id) = navigation.searchTarget?.destination else { return }
        composingNew = false
        searchSession = session
        searchThread = thread
    }

    // MARK: Conversation side

    @ViewBuilder private func conversation(single: Bool) -> some View {
        let back: (() -> Void)? = single ? {
            leavingNew {
                navigateConversation {
                    composingNew = false
                    navigation.selectThread(nil)
                }
            }
        } : nil
        Group {
            if composingNew {
                NewMessagesNewConversation(draft: newDraft, back: back, onClose: { leavingNew { composingNew = false } }) { id in
                    composingNew = false
                    newDraft.reset()
                    await refresh()
                    navigation.selectThread(id)
                }
            } else if let thread = selectedThread {
                NewConversationView(thread: thread, me: me, back: back) { await refresh() }
                    .id(thread.threadId)
            } else {
                NewUIEmptyState(icon: Symbol.message, title: placeholderTitle) {
                    if records.isEmpty, state.lastSuccess != nil, ParityGate.writes {
                        NewUIEmptyAction(title: "New message", symbol: Symbol.compose, action: startNew)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var placeholderTitle: LocalizedStringKey {
        if selectedID != nil { return "This conversation is unavailable" }
        if records.isEmpty, state.lastSuccess != nil { return "No messages" }
        return "No conversation selected"
    }

    // MARK: List side

    private var list: some View {
        let rows = visible
        let composeAction: (() -> Void)? = ParityGate.writes ? { startNew() } : nil
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                status
                ForEach(rows) { thread in
                    NewMessageRow(
                        thread: thread, me: me, query: query, selected: thread.threadId == selectedID && !composingNew,
                        listFocused: listFocused, draft: navigation.redesignedReplyDrafts[thread.threadId], isLast: thread.id == rows.last?.id
                    ) { select(thread.threadId) }
                    .transition(.opacity)
                }
                footer(rows)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onMoveCommand { move($0, in: rows) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Conversations")
            .padding(.top, 46)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.never)
        .overlay(alignment: .top) {
            NewMessagesListBar(query: $query, unreadOnly: unreadSelection, compose: composeAction)
        }
    }

    private var unreadSelection: Binding<Bool> {
        Binding(get: { unreadOnly }, set: { on in
            let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
            NewHomeInput.animate(animation) {
                unreadOnly = on
                keptID = on ? selectedID : nil
            }
        })
    }

    private func move(_ direction: MoveCommandDirection, in rows: [MessageThread]) {
        guard direction == .up || direction == .down, !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.threadId == selectedID }
        let next = index.map { $0 + (direction == .down ? 1 : -1) } ?? (direction == .down ? 0 : rows.count - 1)
        guard rows.indices.contains(next) else { return }
        select(rows[next].threadId)
    }

    @ViewBuilder private var status: some View {
        if case .failed(let message) = state.phase, state.lastSuccess != nil, message != AppModel.signedOutMessage {
            Label("\(message) Showing the saved copy.", systemImage: Symbol.offline)
                .font(NewUITokens.font(.secondary, .medium))
                .foregroundStyle(tokens.muted)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder private func footer(_ rows: [MessageThread]) -> some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let searching = !trimmed.isEmpty
        if rows.isEmpty {
            if state.lastSuccess == nil {
                switch state.phase {
                case .failed(let message) where message != AppModel.signedOutMessage:
                    VStack(spacing: 10) {
                        Text(message).font(NewUITokens.font(.menu)).foregroundStyle(tokens.muted)
                        NewUIEmptyAction(title: "Retry") { Task { await refresh() } }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 56)
                default:
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 56)
                        .accessibilityLabel("Loading messages")
                }
            } else if records.isEmpty {
                // The conversation side says "No messages" and offers New message.
                EmptyView()
            } else if searching {
                NewUIEmptyState(icon: Symbol.search, title: "No results for “\(trimmed)”") {}
                    .padding(.top, 40)
            } else {
                NewUIEmptyState(icon: Symbol.tray, title: "No unread conversations") {
                    NewUIEmptyAction(title: "Show all") { unreadSelection.wrappedValue = false }
                }
                .padding(.top, 40)
            }
        } else if !searching, !unreadOnly {
            pagination
        }
    }

    @ViewBuilder private var pagination: some View {
        if loader.session == session, loader.isLoadingMore || loader.pageError != nil || loader.cursor != nil {
            VStack(spacing: 8) {
                if let error = loader.pageError {
                    Text(error).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                }
                if loader.isLoadingMore {
                    ProgressView().controlSize(.small)
                } else if loader.cursor != nil {
                    NewUIEmptyAction(title: loader.pageError == nil ? "Load more conversations" : "Retry loading conversations",
                                    small: true) {
                        Task { await loader.loadMore(using: model) }
                    }
                    .disabled(state.phase == .loading)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

// MARK: - List pieces

/// The search field with its unread toggle, and the round New message button: two floating glass
/// controls the list scrolls under.
private struct NewMessagesListBar: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var query: String
    @Binding var unreadOnly: Bool
    let compose: (() -> Void)?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: Symbol.search)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .accessibilityHidden(true)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(NewUITokens.font(.menu))
                    .focused($fieldFocused)
                    .focusEffectDisabled()
                    .accessibilityLabel("Search messages")
                    .onExitCommand { if query.isEmpty { fieldFocused = false } else { query = "" } }
                if !query.isEmpty {
                    NewHomeButton(radius: 9, action: { query = "" }) {
                        Image(systemName: Symbol.clearField)
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 14))
                            .foregroundStyle(tokens.muted)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Clear search")
                }
                NewHomeButton(selected: unreadOnly, radius: 15, action: { unreadOnly.toggle() }) {
                    Image(systemName: unreadOnly ? Symbol.filterFilled : Symbol.filter)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 16))
                        .foregroundStyle(unreadOnly ? tokens.unreadFilterBlue : tokens.muted)
                        .frame(width: 30, height: 28)
                }
                .help("Unread only")
                .accessibilityLabel("Unread only")
                .accessibilityAddTraits(unreadOnly ? .isSelected : [])
            }
            .padding(.leading, 12)
            .padding(.trailing, 2)
            .frame(height: 34)
            .newMessagesGlass(Capsule())
            .contentShape(Capsule())
            .onTapGesture { fieldFocused = true }
            if let compose {
                NewHomeButton(radius: 17, pressScale: 0.97, action: compose) {
                    Image(systemName: Symbol.compose)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 34)
                }
                .newMessagesGlass(Circle())
                .help("New message (⌘N)")
                .accessibilityLabel("New message")
            }
        }
    }
}

private struct NewMessageRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @FocusState private var focused: Bool
    let thread: MessageThread
    let me: Int?
    let query: String
    let selected: Bool
    let listFocused: Bool
    let draft: String?
    let isLast: Bool
    let action: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let title = NewMessagesText.title(thread, me: me, locale: locale)
        let draftText = draft?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let preview = draftText == nil ? NewMessagesText.preview(thread, me: me, matching: query) : nil
        NewHomeButton(selected: selected, keyboardFocused: focused || (selected && listFocused), radius: 12, action: action) {
            HStack(alignment: .center, spacing: 12) {
                NewMessagesBadge(badge: NewMessagesText.badge(thread, me: me, locale: locale), colorSeed: thread.threadId)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title)
                            .font(NewUITokens.font(.content, thread.hasUnread ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let date = thread.lastMessage?.created {
                            Text(ThreadText.listStamp(date))
                                .font(NewUITokens.font(.secondary))
                                .foregroundStyle(tokens.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    if let draftText {
                        (Text("Draft").fontWeight(.semibold).foregroundStyle(tokens.text) + Text(" \(draftText)"))
                            .font(NewUITokens.font(.menu))
                            .foregroundStyle(tokens.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    } else if let preview {
                        Text(preview)
                            .font(NewUITokens.font(.menu))
                            .foregroundStyle(tokens.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if thread.hasUnread {
                    Circle().fill(tokens.sentBubble).frame(width: 6, height: 6).offset(x: -1)
                        .accessibilityHidden(true)
                }
            }
        }
        .focused($focused)
        .overlay(alignment: .bottom) {
            if !isLast && !selected {
                Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, 62).padding(.trailing, 12)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(title: title, preview: draftText.map { String(localized: "Draft: \($0)") } ?? preview))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }

    private func label(title: String, preview: String?) -> String {
        var parts = [title]
        if thread.hasUnread { parts.insert(String(localized: "Unread"), at: 0) }
        if let preview { parts.append(preview) }
        if let date = thread.lastMessage?.created { parts.append(ThreadText.listStamp(date)) }
        return parts.joined(separator: ". ")
    }
}

// MARK: - Shared small pieces
