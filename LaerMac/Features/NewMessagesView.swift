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
    @Environment(\.calendar) private var calendar
    /// Set at midnight, so what the page calls today moves on with the date.
    @State private var today: Date?
    @State private var loader = ConversationLoader()
    @State private var query = ""
    @State private var searchTexts = NewMessagesSearchTexts()
    @State private var unreadOnly = false
    /// The conversation being read stays in the unread filter until the person leaves it.
    @State private var keptID: Int?
    /// The conversation a search result opened, which the list may not have loaded.
    @State private var searched: (session: CollectionSession, thread: MessageThread?)?
    @FocusState private var listFocused: Bool
    /// In one column, the conversation the arrow keys are on; Return opens it in the list's place.
    @State private var listedID: Int?
    /// The conversation the keyboard opened in the list's place: its reply field takes the keyboard, and the list
    /// gets it back.
    @State private var keyboardOpenedID: Int?
    /// The conversation a new message just started, whose reply field takes the keyboard.
    @State private var focusedReplyID: Int?
    /// The request the arrow keys opened the new message with: the keyboard then stays in the list.
    @State private var listedRequest: Int?
    /// Goes up when the person asks for what is new, so the open conversation is read too.
    @State private var refreshes = 0
    @State private var sends = 0
    /// A message was on its way when this page opened. The page it was sent from is gone, so this one reads what came of it.
    @State private var awaitsSend = false

    /// The time now; a test sets its own.
    var clock: () -> Date = { Date() }

    private static let singleColumnBelow: CGFloat = 700
    private static let narrowBelow: CGFloat = 440

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var session: CollectionSession { CollectionSession(model) }
    private var records: [MessageThread] { loader.session == session ? loader.records : [] }
    private var state: CollectionState { loader.session == session ? loader.state : CollectionState() }
    private var selectedID: Int? { navigation.selectedThread }
    private var drafts: AccountDrafts? { model.account?.drafts }
    private var me: Int? {
        if case .ready(let person) = model.authState { return person.personId }
        return nil
    }

    private var visible: [MessageThread] {
        NewMessagesText.visible(records, query: query, in: searchTexts.plain, unreadOnly: unreadOnly, keeping: keptID, me: me, locale: locale)
    }

    private var selectedThread: MessageThread? {
        records.first { $0.threadId == selectedID }
            ?? searched.flatMap { $0.session == session && $0.thread?.threadId == selectedID ? $0.thread : nil }
    }

    private var writingNew: Bool { navigation.isWritingNewMessage }
    private var showsConversation: Bool { writingNew || selectedID != nil }

    /// A loaded inbox with no conversations: there is nothing to search or filter, so the page is one pane
    /// instead of a list column holding only its search bar. A conversation opened from search still shows
    /// the usual two columns.
    private var isEmptyInbox: Bool {
        records.isEmpty && state.lastSuccess != nil && selectedID == nil && (writingNew || drafts?.newMessage.hasContent != true)
    }

    var body: some View {
        GeometryReader { proxy in
            let single = proxy.size.width < Self.singleColumnBelow
            let narrow = proxy.size.width < Self.narrowBelow
            let sideEdge = narrow && showsConversation ? Space.s8 : single ? Space.s16 : Space.pageEdge
            let slides = single && !isEmptyInbox
            Group {
                if isEmptyInbox {
                    conversation(single: single)
                        .overlay(alignment: .top) { if !writingNew { status } }
                } else if single {
                    // Each page carries its own margins, so the slide is cut at the window's edge and not at a shadow.
                    ZStack {
                        if showsConversation {
                            conversation(single: true)
                                .padding(.horizontal, sideEdge).padding(.top, Space.s16).padding(.bottom, Space.s12)
                                .transition(.move(edge: .trailing))
                        } else {
                            list(single: true)
                                .padding(.horizontal, sideEdge).padding(.top, Space.s16).padding(.bottom, Space.s12)
                                .transition(.move(edge: .leading))
                        }
                    }
                    .clipped()
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        list(single: false).frame(width: min(336, max(236, proxy.size.width * 0.30)))
                        // From the page's top edge to its bottom, past the page's own top margin.
                        Rectangle().fill(tokens.scheduleLine).frame(width: 0.5)
                            .padding(.top, -Space.s16)
                            .padding(.leading, Space.s16)
                            .accessibilityHidden(true)
                        conversation(single: false)
                    }
                }
            }
            .environment(\.messagesAreNarrow, narrow)
            .environment(\.messagesToday, today ?? calendar.startOfDay(for: clock()))
            .padding(.leading, slides ? 0 : sideEdge)
            .padding(.trailing, slides || !single ? 0 : sideEdge)
            .padding(.top, slides ? 0 : Space.s16)
            .padding(.bottom, single && !slides ? Space.s12 : 0)
        }
        .background(tokens.canvas)
        .foregroundStyle(tokens.text)
        .tint(tokens.text)
        .navigationTitle("Messages")
        .accessibilityIdentifier("messages.redesigned")
        .task(id: session) { await loader.load(using: model) }
        .task(id: query.isBlank ? [] : records) { if !query.isBlank { await searchTexts.read(records) } }
        .task(id: SearchRequest(target: navigation.searchTarget?.id, session: session)) { await openSearchTarget() }
        .onChange(of: selectedID) { _, id in
            if unreadOnly, let id { keptID = id } else if id == nil { keptID = nil }
            if id == nil, keyboardOpenedID != nil { Task { listFocused = true } }
            if id != keyboardOpenedID { keyboardOpenedID = nil }
            if id != focusedReplyID { focusedReplyID = nil }
        }
        .onAppear { awaitsSend = drafts?.isSendingMessage == true }
        .onChange(of: drafts?.messagesSent) {
            guard awaitsSend else { return }
            Task {
                await refresh(afterSend: true)
                sends += 1
                awaitsSend = drafts?.isSendingMessage == true
            }
        }
        .refreshAction { await refreshAll() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            today = calendar.startOfDay(for: clock())
        }
        // The list only: reading the conversation marks it read on the site, so it does that itself when it is in front.
        .onChange(of: model.staleChecks) {
            if SnapshotFreshness.isDue(lastSuccess: state.lastSuccess) { Task { await refresh() } }
        }
        .background {
            Button("New message") { startNew() }
                .shortcut(.newMessage)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private struct SearchRequest: Equatable {
        var target: String?
        var session: CollectionSession
    }

    private func refresh(afterSend: Bool = false) async {
        await loader.refresh(using: model, afterSend: afterSend)
        await model.refreshUnreadThreadCount()
    }

    /// The list, then the open conversation, which by then is known to hold something new or not.
    private func refreshAll() async {
        await refresh()
        refreshes += 1
    }

    private func startNew() {
        navigateConversation { navigation.writeNewMessage() }
    }

    private func select(_ id: Int) {
        if id == selectedID { refreshes += 1 }
        navigateConversation { navigation.selectThread(id) }
    }

    private func navigateConversation(_ change: () -> Void) {
        let animation = NewHomeInput.pointerAnimation(
            Motion.sidebarCollapse, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
        NewHomeInput.animate(animation, change)
    }

    private func openSearchTarget() async {
        guard case .thread(let id) = navigation.searchTarget?.destination else { return }
        let session = session
        let thread = await model.account?.search.savedThread(id: id)
        guard session.isCurrent(model), case .thread(id) = navigation.searchTarget?.destination else { return }
        searched = (session, thread)
    }

    // MARK: Conversation side

    @ViewBuilder private func conversation(single: Bool) -> some View {
        let back: (() -> Void)? = single ? { navigateConversation { navigation.selectThread(nil) } } : nil
        Group {
            if writingNew, let draft = drafts?.newMessage {
                NewMessagesNewConversation(
                    draft: draft, back: back, takesKeyboard: navigation.newMessageRequests != listedRequest,
                    onClose: { navigateConversation { navigation.closeNewMessage() } }, settling: { await refresh(afterSend: true) }
                ) { id, takesKeyboard in
                    // The person may have gone on to something else while it was being sent.
                    guard drafts?.newMessage === draft, navigation.isWritingNewMessage else { return }
                    // The next message is typed on without a click.
                    if takesKeyboard { focusedReplyID = id }
                    navigation.selectThread(id)
                }
            } else if let thread = selectedThread, let drafts {
                NewConversationView(drafts: drafts, thread: thread, me: me, focusesReply: [keyboardOpenedID, focusedReplyID].contains(thread.threadId),
                                    refreshes: refreshes, sends: sends, back: back) { newest in
                    loader.markRead(thread.threadId, through: newest)
                    await refresh(afterSend: true)
                }
                    .id(thread.threadId)
            } else if selectedID != nil, case .failed(let message) = state.phase, message != AppModel.signedOutMessage {
                NewUIEmptyState(icon: Symbol.message, title: "\(message)") {
                    NewUIEmptyAction(title: "Retry") { Task { await refresh() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedID != nil, state.phase == .loading || state.phase == .idle && state.lastSuccess == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading messages")
            } else if selectedID != nil, state.lastSuccess == nil {
                // The session has ended, which the banner over the window says, with its own Sign in.
                Color.clear
            } else {
                NewUIEmptyState(icon: Symbol.message, title: placeholderTitle) {
                    if records.isEmpty, state.lastSuccess != nil {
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

    private func list(single: Bool) -> some View {
        let rows = visible
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                status
                if query.isBlank, !unreadOnly, let draft = drafts?.newMessage {
                    NewMessageDraftRow(draft: draft, me: me,
                                       selected: single ? listFocused && listedID == NewMessageDraftRow.id : writingNew, listFocused: listFocused, action: startNew)
                }
                ForEach(rows) { thread in
                    NewMessageRow(
                        thread: thread, me: me, query: query, texts: searchTexts.plain,
                        selected: single ? listFocused && thread.threadId == listedID : thread.threadId == selectedID,
                        listFocused: listFocused, draft: replyDraft(thread), isLast: thread.id == rows.last?.id
                    ) { select(thread.threadId) }
                    .transition(.opacity)
                }
                footer(rows)
            }
            .keyboardList()
            .focused($listFocused)
            .onChange(of: listFocused) { _, focused in
                // Tab shows where the keyboard is at once, as in a course's files. Beside a conversation, a row is an open one.
                guard focused, single, !NewHomeInput.isPointer, !listed(rows).contains(where: { $0 == listedID }) else { return }
                listedID = listed(rows).first
            }
            .onMoveCommand { move($0, in: rows, single: single) }
            .onKeyPress(.return, phases: .down) { press in
                guard single, listFocused, press.modifiers.isEmpty, let listedID, listed(rows).contains(listedID)
                else { return .ignored }
                if listedID == NewMessageDraftRow.id {
                    startNew()
                    return .handled
                }
                keyboardOpenedID = listedID
                select(listedID)
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Conversations")
            .padding(.top, NewMessagesBackButton.barHeight + Space.s12)
            .padding(.bottom, Space.pageEdge)
        }
        .scrollIndicators(.never)
        .overlay(alignment: .top) {
            NewMessagesListBar(query: $query, unreadOnly: unreadSelection, compose: { startNew() })
                .frame(height: NewMessagesBackButton.barHeight)
        }
    }

    private func replyDraft(_ thread: MessageThread) -> String? {
        drafts?.redesignedReplyDrafts[thread.threadId]?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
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

    private func move(_ direction: MoveCommandDirection, in rows: [MessageThread], single: Bool) {
        let ids = listed(rows)
        guard direction == .up || direction == .down, !ids.isEmpty else { return }
        let current = single ? listedID : writingNew ? NewMessageDraftRow.id : selectedID
        let index = ids.firstIndex { $0 == current }
        let next = index.map { $0 + (direction == .down ? 1 : -1) } ?? (direction == .down ? 0 : ids.count - 1)
        guard ids.indices.contains(next) else { return }
        if single {
            listedID = ids[next]
        } else if ids[next] == NewMessageDraftRow.id {
            listedRequest = navigation.newMessageRequests + 1
            startNew()
        } else {
            select(ids[next])
        }
    }

    /// The rows the arrow keys go through, the unsent new message first. Read as a key is pressed, never by the list
    /// itself: typing the message would draw it again.
    private func listed(_ rows: [MessageThread]) -> [Int] {
        let showsDraft = query.isBlank && !unreadOnly && drafts?.newMessage.hasContent == true
        return (showsDraft ? [NewMessageDraftRow.id] : []) + rows.map(\.threadId)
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
                // The whole page says "No messages" and offers New message (`isEmptyInbox`); this is only a
                // conversation opened from search while the list itself is empty.
                EmptyView()
            } else if searching {
                NewUIEmptyState(icon: Symbol.search, title: "No results for “\(trimmed)”") {}
                    .padding(.top, 40)
                pagination(searching: true)
            } else {
                NewUIEmptyState(icon: Symbol.tray, title: loader.cursor == nil ? "No unread conversations" : "No unread in the newest conversations") {
                    NewUIEmptyAction(title: "Show all") { unreadSelection.wrappedValue = false }
                }
                .padding(.top, 40)
                pagination(searching: false)
            }
        } else {
            pagination(searching: searching)
        }
    }

    /// Search and the unread filter look through the conversations read so far, so the older ones stay in reach.
    @ViewBuilder private func pagination(searching: Bool) -> some View {
        if loader.session == session, loader.isLoadingMore || loader.pageError != nil || loader.cursor != nil {
            VStack(spacing: 8) {
                if let error = loader.pageError {
                    Text(error).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                }
                if loader.isLoadingMore {
                    ProgressView().controlSize(.small)
                } else if loader.cursor != nil {
                    NewUIEmptyAction(title: loader.pageError != nil ? "Retry loading conversations"
                                        : searching ? "Search older conversations" : "Load more conversations",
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

/// The search field with its unread toggle, and the round New message button: two floating
/// controls the list scrolls under.
private struct NewMessagesListBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Binding var query: String
    @Binding var unreadOnly: Bool
    let compose: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        HStack(spacing: Space.s8) {
            HStack(spacing: Space.s6) {
                Image(systemName: Symbol.search)
                    .font(.system(size: GlyphSize.control, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .accessibilityHidden(true)
                TextField("Search Messages", text: $query, prompt: Text("Search Messages").foregroundStyle(tokens.muted))
                    .textFieldStyle(.plain)
                    .font(NewUITokens.font(.control))
                    .focused($fieldFocused)
                    .focusEffectDisabled()
                    .accessibilityLabel("Search messages")
                    .onExitCommand { if query.isEmpty { fieldFocused = false } else { query = "" } }
                if !query.isEmpty {
                    NewHomeButton(radius: Radius.m, action: { query = "" }) {
                        Image(systemName: Symbol.clearField)
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: GlyphSize.control))
                            .foregroundStyle(tokens.muted)
                            .frame(width: Size.controlSmall, height: Size.controlSmall)
                    }
                    .accessibilityLabel("Clear search")
                }
                NewHomeButton(selected: unreadOnly, radius: Size.controlFloating / 2, action: { unreadOnly.toggle() }) {
                    Image(systemName: unreadOnly ? Symbol.filterFilled : Symbol.filter)
                        .font(.system(size: GlyphSize.row))
                        .foregroundStyle(unreadOnly ? tokens.unreadFilterBlue : tokens.muted)
                        .frame(width: Size.control, height: Size.control)
                }
                .help("Unread only")
                .accessibilityLabel("Unread only")
                .accessibilityAddTraits(unreadOnly ? .isSelected : [])
            }
            .padding(.leading, Space.s12)
            .padding(.trailing, Space.s2)
            .frame(height: Size.controlFloating)
            .floatingSurface(in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { fieldFocused = true }
            NewHomeButton(shaped: true, radius: Size.controlFloating / 2, pressScale: 0.97, action: compose) {
                Image(systemName: Symbol.compose)
                    .font(.system(size: GlyphSize.row, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .frame(width: Size.controlFloating, height: Size.controlFloating)
            }
            .floatingSurface(in: Circle())
            .help(model.shortcuts.hint("New message", .newMessage))
            .accessibilityLabel("New message")
        }
    }
}

/// The unsent new message, first in the list, as Apple's Messages keeps one. A view of its own, so typing redraws this
/// row and not the list.
private struct NewMessageDraftRow: View {
    /// No conversation of the site's has this one.
    static let id = 0
    let draft: NewMessageDraft
    let me: Int?
    let selected: Bool
    let listFocused: Bool
    let action: () -> Void

    var body: some View {
        if draft.hasContent {
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? draft.compose.attachments.names.formatted(.list(type: .and)).nonEmpty
                ?? String(localized: "No text yet")
            NewMessageRow(
                thread: MessageThread(threadId: Self.id, participants: draft.recipients.map { ParityPerson(personId: $0.recipientId, fullName: $0.label) }
                    + (draft.recipients.isEmpty ? [] : [ParityPerson(personId: me)])),
                untitled: draft.recipients.isEmpty ? String(localized: "New message") : nil,
                me: me, query: "", selected: selected, listFocused: listFocused,
                draft: text, draftState: state, isLast: false, action: action
            )
        }
    }

    private var state: String {
        switch draft.compose.action.phase {
        case .idle: String(localized: "Draft")
        case .running: String(localized: "Sending…")
        case .failed: String(localized: "Not sent")
        }
    }
}

private struct NewMessageRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.messagesToday) private var today
    @FocusState private var focused: Bool
    let thread: MessageThread
    var untitled: String?
    let me: Int?
    let query: String
    var texts: [String: String] = [:]
    let selected: Bool
    let listFocused: Bool
    let draft: String?
    var draftState = String(localized: "Draft")
    let isLast: Bool
    let action: () -> Void

    /// Room for the unread dot before the circle.
    private static let leading: CGFloat = 20
    private static let vertical: CGFloat = 10

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let title = untitled ?? NewMessagesText.title(thread, me: me, locale: locale)
        let preview = draft == nil ? NewMessagesText.preview(thread, me: me, matching: query, in: texts) : nil
        NewHomeButton(selected: selected, keyboardFocused: focused || (selected && listFocused), radius: Radius.m, action: action) {
            HStack(alignment: .center, spacing: Space.s12) {
                NewMessagesBadge(badge: NewMessagesText.badge(thread, me: me, locale: locale), colorSeed: thread.threadId)
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                        Text(title)
                            .font(NewUITokens.font(.body, thread.hasUnread ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: Space.s4)
                        if let date = thread.lastMessage?.created {
                            Text(NewMessagesText.listStamp(date, now: today ?? .now, calendar: calendar, locale: locale))
                                .font(NewUITokens.font(.caption))
                                .foregroundStyle(tokens.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    if let draft {
                        (Text(draftState).fontWeight(.semibold).foregroundStyle(tokens.text) + Text(verbatim: " \(draft)"))
                            .font(NewUITokens.font(.caption))
                            .foregroundStyle(tokens.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    } else if let preview {
                        Text(preview)
                            .font(NewUITokens.font(.caption))
                            .foregroundStyle(tokens.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.leading, Self.leading)
            .padding(.trailing, Space.s12)
            .padding(.vertical, Self.vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if thread.hasUnread {
                    Circle().fill(tokens.unreadFilterBlue).frame(width: 7, height: 7)
                        // In the middle of the margin before the circle.
                        .frame(width: Self.leading)
                        .accessibilityHidden(true)
                }
            }
        }
        .focused($focused)
        .overlay(alignment: .bottom) {
            if !isLast && !selected {
                Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, Self.leading + 32 + Space.s12).padding(.trailing, Space.s12)
            }
        }
        // Replacing the button's children with one label drops its press action, so VoiceOver
        // and other assistive tools could not open a conversation; give both back.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(title: title, preview: draft.map { "\(draftState): \($0)" } ?? preview))
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { action() }
        .help(title)
    }

    private func label(title: String, preview: String?) -> String {
        var parts = [title]
        if thread.hasUnread { parts.insert(String(localized: "Unread"), at: 0) }
        if let preview { parts.append(preview) }
        if let date = thread.lastMessage?.created { parts.append(NewMessagesText.listStamp(date, now: today ?? .now, calendar: calendar, locale: locale)) }
        // A preview that ends a sentence already has its stop: "Send it as one file. Thursday".
        return parts.reduce("") { text, part in
            guard !text.isEmpty else { return part }
            return text + (text.last.map { ".!?…".contains($0) } == true ? " " : ". ") + part
        }
    }
}
