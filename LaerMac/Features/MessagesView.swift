import LaerCore
import SwiftUI

/// Message threads beside the open conversation.
struct MessagesView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var loader = ConversationLoader()
    private var session: CollectionSession { CollectionSession(model) }
    private var records: [MessageThread] { loader.session == session ? loader.records : [] }
    /// In `Navigation`, so each conversation opened is a history entry.
    private var selectedThread: Int? { navigation.selectedThread }
    @State private var searchThread: MessageThread?
    @State private var searchSession: CollectionSession?
    @State private var composingNew = false
    @State private var newMessageRequests = 0

    var body: some View {
        HStack(spacing: 0) {
            threadList
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 320)
            Rectangle().fill(Color.border).frame(width: 1)
            Group {
                if composingNew {
                    NewMessageView(kept: navigation.classicNewMessage, requests: newMessageRequests, onClose: { composingNew = false }) { threadId in
                        composingNew = false
                        await loader.refresh(using: model, afterSend: true)
                        navigation.selectThread(threadId)
                    }
                } else if let thread = records.first(where: { $0.threadId == selectedThread })
                            ?? (searchSession == session ? searchThread.flatMap { $0.threadId == selectedThread ? $0 : nil } : nil) {
                    ThreadView(thread: thread, me: myId) { await loader.refresh(using: model, afterSend: true) }
                        .id(thread.threadId)
                } else {
                    // Centred in the pane, like Mail with no message selected.
                    Group {
                        if selectedThread != nil { EmptyLine("This conversation is unavailable") }
                        else { EmptyLine(records.isEmpty ? "" : "Choose a conversation") }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.stage)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle("Messages")
        // Back and Forward open a conversation without a click in the list.
        .onChange(of: selectedThread) { _, thread in if thread != nil { composingNew = false } }
        .task(id: session) { await loader.load(using: model) }
        .task(id: SearchRequest(target: navigation.searchTarget?.id, session: session)) {
            guard case .thread(let id) = navigation.searchTarget?.destination else { return }
            let session = session
            let thread = await model.savedSearchThread(id: id, session: session)
            guard session.isCurrent(model), case .thread(id) = navigation.searchTarget?.destination else { return }
            composingNew = false
            searchSession = session
            searchThread = thread
        }
        .refreshAction { await loader.refresh(using: model) }
    }

    private struct SearchRequest: Equatable {
        var target: String?
        var session: CollectionSession
    }

    private var myId: Int? {
        if case .ready(let person) = model.authState { return person.personId }
        return nil
    }

    private var threadList: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The same title, leading inset and top inset as every other page. The button sits in the
            // header's own row, so it is centred on the title's line.
            PageHeader(title: "Messages") {
                if ParityGate.writes {
                    IconButton(Symbol.compose, label: "New message") {
                        composingNew = true
                        newMessageRequests += 1
                        navigation.selectThread(nil)
                    }
                    .help("New message")
                    .shortcut(.newMessage)
                }
            }
            .padding(.top, Size.contentInset)
            .padding(.leading, Space.page)
            // The glyph, not the button's hover square, ends where the rows' times end (12pt in).
            .padding(.trailing, Space.s6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    FreshnessLine(state: loader.session == session ? loader.state : CollectionState())
                        .padding(.horizontal, Space.s8)
                    if records.isEmpty {
                        EmptyState(state: loader.session == session ? loader.state : CollectionState(), empty: "No messages")
                            .padding(.horizontal, Space.s8)
                    }
                    ForEach(records) { thread in
                        RowButton(selected: thread.threadId == selectedThread, action: {
                            composingNew = false
                            navigation.selectThread(thread.threadId)
                        }) {
                            ThreadRow(thread: thread, me: myId,
                                      draft: navigation.replyDrafts[thread.threadId])
                        }
                        // A divided row with its own line: its fill covers that line and the one above.
                        .environment(\.rowDividerHidden, true)
                        .environment(\.rowVerticalPadding, Space.s8)
                        .dividedRows()
                        .background(alignment: .bottom) {
                            // A hairline between rows only, from the text's leading edge.
                            if thread.id != records.last?.id {
                                Rectangle().fill(Color.border).frame(height: 1)
                                    .padding(.leading, Space.s8 + ThreadHeader.gutter + ThreadHeader.dotGap + 28 + Space.s6)
                                    .padding(.trailing, Space.s8)
                            }
                        }
                    }
                    if loader.session == session { pagination }
                }
                .padding(.horizontal, Space.s4)
            }
        }
        .background(Color.stage)
    }
    @ViewBuilder private var pagination: some View {
        if loader.isLoadingMore || loader.pageError != nil || loader.cursor != nil {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let error = loader.pageError { ErrorLine(error) }
                if loader.isLoadingMore {
                    Spinner()
                } else if loader.cursor != nil {
                    TextButton(loader.pageError == nil ? "Load more conversations" : "Retry loading conversations") {
                        Task { await loader.loadMore(using: model) }
                    }
                    .disabled(loader.state.phase == .loading)
                } else {
                    TextButton("Reload conversations") { Task { await loader.refresh(using: model) } }
                        .disabled(loader.state.phase == .loading)
                }
            }
            .padding(Space.s8)
        }
    }
}

/// The sidebar keeps its own checkpoint, since Home also caches a preview of the first page.
@MainActor
@Observable
final class ConversationLoader {
    private(set) var session: CollectionSession?
    private(set) var records: [MessageThread] = []
    private(set) var state = CollectionState()
    private(set) var cursor: Int64?
    private(set) var pageError: String?
    private var pendingPage: (id: UUID, isAppend: Bool)?

    var isLoadingMore: Bool { pendingPage?.isAppend == true }

    private func scope(to model: AppModel) -> CollectionSession {
        let current = CollectionSession(model)
        if session != current {
            session = current
            records = []
            state = CollectionState()
            cursor = nil
            pageError = nil
            pendingPage = nil
        }
        return current
    }

    func load(using model: AppModel) async {
        guard !Task.isCancelled else { return }
        let session = scope(to: model)
        if state.lastSuccess == nil, pendingPage == nil {
            let cached = await session.store?.saved(.conversations())
            let preview = cached == nil ? await session.store?.saved(.messageThreads) : nil
            guard session.isCurrent(model), pendingPage == nil else { return }
            if let saved = cached ?? preview, state.lastSuccess == nil {
                records = Self.unique(saved.records)
                state.lastSuccess = saved.lastSuccess
                cursor = cached?.checkpoint.flatMap(Int64.init)
            }
        }
        await refresh(using: model)
    }

    /// A read already under way may have begun before what the person just did, so `afterSend` reads again in its place.
    func refresh(using model: AppModel, afterSend: Bool = false) async {
        await fetchPage(using: model, append: false, replacing: afterSend)
    }

    /// Reading a conversation marks it read on the site. A page loaded earlier is not read again to say so. A message
    /// newer than the last one read, which only the list has heard of, stays unread.
    func markRead(_ threadId: Int, through message: Int64?) {
        guard let message, let index = records.firstIndex(where: { $0.threadId == threadId }) else { return }
        records[index].lastReadMessageId = max(message, records[index].lastReadMessageId ?? message)
    }

    func loadMore(using model: AppModel) async {
        await fetchPage(using: model, append: true)
    }

    private func fetchPage(using model: AppModel, append: Bool, replacing: Bool = false) async {
        guard !Task.isCancelled else { return }
        let session = scope(to: model)
        if append {
            guard pendingPage == nil, cursor != nil else { return }
        } else {
            guard replacing || state.phase != .loading else { return }
        }

        let request = UUID()
        pendingPage = (request, append)
        let before = append ? cursor : nil
        if !append { state.phase = .loading }
        pageError = nil
        defer {
            if pendingPage?.id == request {
                pendingPage = nil
                if state.phase == .loading { state.phase = .idle }
            }
        }
        do {
            let collection = SnapshotCollection.conversations(before: before)
            let page = replacing
                ? try await model.fetch(key: "\(collection.readKey)-\(request)") { try await collection.read($0) }
                : try await model.fetch(collection)
            guard session.isCurrent(model), pendingPage?.id == request else { return }
            let next = page.isComplete ? nil : MessageThread.nextConversationCursor(in: page.items, after: before)
            let now = Date()
            var isComplete = page.isComplete
            if append {
                records = Self.unique(records + page.items)
                cursor = next ?? (page.isComplete ? nil : before)
            } else if next != nil, let boundary = page.items.last,
                      let index = records.firstIndex(where: { $0.threadId == boundary.threadId }),
                      boundary.sortIndex == records[index].sortIndex, index < records.count - 1 {
                // The new head overlaps the old one, so the previously loaded tail is still contiguous.
                records = Self.unique(page.items + Array(records.dropFirst(index + 1)))
                // With no cursor left, the old tail ran to the end, so the merged list is complete.
                isComplete = cursor == nil
            } else {
                records = Self.unique(page.items)
                cursor = next
            }
            if !page.isComplete && next == nil {
                pageError = String(localized: "Laer couldn’t find the next page of conversations.")
            }
            state = CollectionState(phase: .idle, lastSuccess: now)
            let result = PagedResult(items: records, isComplete: isComplete)
            _ = await session.store?.commit(result, to: collection, at: now, checkpoint: cursor.map(String.init))
        } catch is CancellationError, RefreshError.staleGeneration {
            return
        } catch {
            guard session.isCurrent(model), pendingPage?.id == request else { return }
            let message = model.message(for: error)
            if append { pageError = message } else { state.phase = .failed(message) }
        }
    }

    private static func unique(_ threads: [MessageThread]) -> [MessageThread] {
        var seen: Set<Int> = []
        return threads.filter { seen.insert($0.threadId).inserted }
    }
}

private struct ThreadRow: View {
    let thread: MessageThread
    let me: Int?
    /// Unsent reply text, shown in place of the last message, as Mail marks a draft.
    var draft: String?

    var body: some View {
        let who = ThreadText.avatarPerson(thread, me: me)
        HStack(alignment: .center, spacing: ThreadHeader.dotGap) {
            // Unread is a dot and a semibold title; selection is the row's fill. The dot's gutter is
            // kept on every row so avatars and names align, with the avatar under the page title.
            Circle()
                .fill(thread.hasUnread ? Color.accent : Color.clear)
                .frame(width: ThreadHeader.dot, height: ThreadHeader.dot)
                .frame(width: ThreadHeader.gutter)
                .accessibilityHidden(true)
            HStack(alignment: .center, spacing: Space.s6) {
                Avatar(name: who.name, imageURL: who.imageURL, size: 28)
                textColumn
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(thread.hasUnread ? "Unread" : "")
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                Text(ThreadText.title(thread, me: me))
                    .font(Type.t13.weight(thread.hasUnread ? .semibold : .regular))
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                Spacer(minLength: Space.s4)
                if let date = thread.lastMessage?.created {
                    Text(ThreadText.listStamp(date))
                        .font(Type.t12.weight(.regular))
                        .foregroundStyle(Color.textMuted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            if let draft, !draft.isBlank {
                HStack(spacing: Space.s4) {
                    Text("Draft")
                        .foregroundStyle(Color.danger)
                    Text(draft.trimmingCharacters(in: .whitespacesAndNewlines))
                        .foregroundStyle(Color.textMuted)
                }
                .font(Type.t12.weight(.regular))
                .lineLimit(1)
            } else if let preview = ThreadText.preview(thread) {
                Text(preview)
                    .font(Type.t12.weight(.regular))
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(1)
            }
        }
    }
}

@MainActor
enum ThreadText {
    /// The thread's name, or its other participants; the signed-in person is left out.
    static func title(_ thread: MessageThread, me: Int? = nil) -> String {
        if let name = thread.name, !name.isEmpty { return name }
        let others = (thread.participants ?? []).filter { me == nil || $0.personId != me }
        let names = (others.isEmpty ? thread.participants ?? [] : others).compactMap(\.fullName).filter { !$0.isEmpty }
        if !names.isEmpty { return names.formatted(.list(type: .and)) }
        return "Conversation"
    }

    /// Whose picture stands for a thread in a list: the other person in a one-to-one thread, the
    /// thread's own name (initials) in a named group, else its first other participant.
    static func avatarPerson(_ thread: MessageThread, me: Int?) -> (name: String, imageURL: String?) {
        let people = thread.participants ?? []
        let others = people.filter { me == nil || $0.personId != me }
        if others.count > 1, let name = thread.name, !name.isEmpty { return (name, nil) }
        if let person = others.first ?? people.first {
            return (person.fullName ?? title(thread, me: me), person.imageURLString)
        }
        return (title(thread, me: me), nil)
    }

    /// The other participants, when the thread has its own name and they add something to it.
    static func participants(_ thread: MessageThread, me: Int?) -> String? {
        guard let name = thread.name, !name.isEmpty else { return nil }
        let others = (thread.participants ?? []).filter { me == nil || $0.personId != me }
        let names = others.compactMap(\.fullName).filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }

    /// What sits under a thread's title: the other people in a named thread, else how many are in a group.
    static func subtitle(_ thread: MessageThread, me: Int?) -> String? {
        if let people = participants(thread, me: me) { return people }
        let count = thread.participants?.count ?? 0
        return count > 2 ? "\(count) participants" : nil
    }

    /// "Yesterday" in the user's language, made once rather than per row.
    private static let yesterdayWord: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()

    /// A list stamp: the time today, "Yesterday", the weekday within six days, else a short date.
    static func listStamp(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<0: return date.formatted(.dateTime.day().month(.abbreviated))
        case 0: return StudyDates.time(date)
        case 1: return yesterdayWord.string(from: date)
        case 2...6: return date.formatted(.dateTime.weekday(.wide))
        default:
            return calendar.isDate(date, equalTo: now, toGranularity: .year)
                ? date.formatted(.dateTime.day().month(.abbreviated))
                : date.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }

    /// A message's time: the clock time today, else the day as `StudyDates.relative` gives it, with
    /// the time kept for older messages too.
    static func messageStamp(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return StudyDates.time(date) }
        let days = abs(calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
        if days <= 6 { return StudyDates.relative(date, now: now) }
        return calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
            : date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute())
    }

    static func preview(_ thread: MessageThread) -> String? {
        guard let message = thread.lastMessage else { return nil }
        let text = RichTextCache.preview(message.text ?? "")
        let body = text.isEmpty ? (message.attachmentName ?? "") : text
        guard !body.isEmpty else { return nil }
        // The sender is obvious in a one-to-one thread; name them only in groups.
        let isGroup = (thread.participants?.count ?? 0) > 2
        if isGroup, let author = message.createdByName, !author.isEmpty { return "\(author): \(body)" }
        return body
    }
}

private struct ThreadView: View {
    @Environment(AppModel.self) private var model
    let thread: MessageThread
    let me: Int?
    let onChange: () async -> Void
    @State private var embedded: [InstantMessage] = []
    @State private var placementPerson: Int?
    @State private var history: [Int64: InstantMessage] = [:]
    @State private var placements: [MessagePlacement] = []
    @State private var hasMoreHistory = false
    @State private var historyState = CollectionState()
    @State private var visibleMessage: Int64?
    @State private var olderCursor: Int64?
    @State private var composerHeight: CGFloat = 0

    private static let historyPageSize = 30
    private static let transcriptEnd = "messages.transcript.end"

    private var embeddedMessages: [InstantMessage] {
        var messages = [thread.lastMessage].compactMap { $0 }
        messages += thread.recentMessages?.items ?? []
        return messages
    }

    private func updatePlacements() {
        placements = MessagePlacement.transcript(embedded: embedded, history: history, me: placementPerson)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The same row height and top padding as the list's "Messages" title, so the two titles
            // share a baseline; smaller than the page title so the conversation does not compete.
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(ThreadText.title(thread, me: me))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                    .frame(minHeight: Size.pageHeader, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = ThreadText.subtitle(thread, me: me) {
                    Text(subtitle)
                        .font(Type.t13)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
            }
            .padding(.top, Size.contentInset)
            .padding(.bottom, Space.s12)
            .padding(.horizontal, Space.page)
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Color.border).frame(height: 1)
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if case .failed(let message) = historyState.phase {
                                HStack(spacing: Space.s8) {
                                    ErrorLine(message)
                                    // Earlier messages are asked for again by scrolling up.
                                    if !loadedHistory { TextButton("Retry") { Task { await loadLatest() } } }
                                }
                                .padding(.bottom, Space.s8)
                            }
                            if placements.isEmpty, loadedHistory {
                                EmptyLine("No messages in this conversation")
                            }
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(placements) { placement in
                                    MessageRow(message: placement.message, threadId: thread.threadId,
                                               placement: placement, isGroup: isGroup,
                                               imageURL: thread.senderImageURLString(for: placement.message),
                                               onDeleted: { gone in
                                                   history[gone.id] = gone
                                                   updatePlacements()
                                               }, onChange: onChange)
                                        .padding(.top, placement.isFirst ? 0 : (placement.startsGroup ? Space.s12 : Space.s2))
                                        .id(placement.message.messageId)
                                }
                            }
                            .scrollTargetLayout()
                            Color.clear
                                .frame(height: composerHeight + Space.s16)
                                .accessibilityHidden(true)
                                .id(Self.transcriptEnd)
                        }
                        .frame(maxWidth: Size.readingColumn, alignment: .leading)
                        .padding(.horizontal, Space.page)
                        .padding(.top, Space.s16)
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .topLeading)
                    }
                    .scrollPosition(id: $visibleMessage, anchor: .top)
                    .defaultScrollAnchor(.bottom)
                    .accessibilityIdentifier("messages.transcript")
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if historyState.phase == .loading { Spinner().padding(.top, Space.s4) }
                }
                .overlay(alignment: .bottom) {
                    if ParityGate.writes {
                        ReplyComposer(threadId: thread.threadId, onSent: onChange)
                            .frame(maxWidth: Size.readingColumn, alignment: .leading)
                            .padding(.horizontal, Space.page)
                            .padding(.bottom, Space.s12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                composerHeight = $0
                            }
                    }
                }
                .onChange(of: placements.last?.id, initial: true) { _, newest in
                    if newest != nil { proxy.scrollTo(Self.transcriptEnd, anchor: .bottom) }
                }
            }
        }
        .background(Color.stage)
        .onChange(of: thread, initial: true) {
            embedded = embeddedMessages
            placementPerson = me
            for message in embedded where history[message.id] != nil {
                history[message.id] = message
            }
            updatePlacements()
        }
        .onChange(of: me) {
            guard placementPerson != me else { return }
            placementPerson = me
            updatePlacements()
        }
        .onChange(of: visibleMessage) { _, visible in requestOlderMessages(near: visible) }
        .task { await loadLatest() }
        .task(id: olderCursor) {
            guard let olderCursor else { return }
            await loadHistory(before: olderCursor)
            self.olderCursor = nil
            if placements.first?.id != olderCursor { requestOlderMessages(near: visibleMessage) }
        }
    }

    private var loadedHistory: Bool { historyState.lastSuccess != nil }

    /// More than two people: received messages carry their sender's name and picture.
    private var isGroup: Bool { (thread.participants?.count ?? 0) > 2 }

    private func requestOlderMessages(near visible: Int64?) {
        guard !Task.isCancelled, hasMoreHistory, olderCursor == nil,
              let visible, placements.prefix(4).contains(where: { $0.id == visible }) else { return }
        olderCursor = placements.first?.id
    }

    private func loadLatest() async {
        await loadHistory(before: nil)
        requestOlderMessages(near: visibleMessage)
    }

    private func loadHistory(before cursor: Int64?) async {
        guard !Task.isCancelled else { return }
        historyState.phase = .loading
        do {
            let threadId = thread.threadId
            let pageSize = Self.historyPageSize
            let key = "messages-\(threadId)-\(cursor.map(String.init) ?? "latest")"
            let list = try await model.fetch(key: key) {
                try await $0.messages(threadId: threadId, before: cursor, pageSize: pageSize)
            }
            try Task.checkCancellation()
            let page = list.messages.filter { message in
                cursor.map { message.id < $0 } ?? true
            }
            if !page.isEmpty {
                for message in page { history[message.id] = message }
                updatePlacements()
            }
            hasMoreHistory = list.hasMore && (cursor == nil || !page.isEmpty)
            historyState = CollectionState(phase: .idle, lastSuccess: Date())
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            historyState.phase = .failed(model.message(for: error))
        }
    }
}

/// Where a message sits in its thread: whose side, and whether it opens a run of messages from
/// the same sender. A run breaks when the sender changes or after a quiet gap.
struct MessagePlacement: Identifiable {
    let message: InstantMessage
    /// Sent by the signed-in person. A sender the app cannot identify counts as received.
    let isMine: Bool
    let startsGroup: Bool
    let isFirst: Bool

    var id: Int64 { message.messageId }

    static let groupGap: TimeInterval = 15 * 60

    static func transcript(embedded: [InstantMessage], history: [Int64: InstantMessage], me: Int?) -> [Self] {
        var messages = Dictionary(embedded.map { ($0.id, $0) }, uniquingKeysWith: { _, full in full })
        // The history request can supply a newer signed attachment URL for an embedded message.
        messages.merge(history) { _, fetched in fetched }
        return place(messages.values.sorted { $0.id < $1.id }, me: me)
    }

    static func place(_ messages: [InstantMessage], me: Int?) -> [MessagePlacement] {
        var result: [MessagePlacement] = []
        var previous: InstantMessage?
        for message in messages {
            let isMine = me != nil && message.createdBy == me
            var starts = true
            if let previous, previous.isSystemMessage != true, message.isSystemMessage != true,
               sender(previous) == sender(message) {
                if let a = previous.created, let b = message.created {
                    starts = b.timeIntervalSince(a) > groupGap
                } else {
                    starts = false
                }
            }
            result.append(MessagePlacement(message: message, isMine: isMine, startsGroup: starts, isFirst: previous == nil))
            previous = message
        }
        return result
    }

    private static func sender(_ message: InstantMessage) -> String {
        if let id = message.createdBy { return "id:\(id)" }
        return "name:\(message.createdByName ?? "")"
    }
}

private struct MessageRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: InstantMessage
    let threadId: Int
    let placement: MessagePlacement
    let isGroup: Bool
    /// The sender's picture, resolved from the thread's participants.
    let imageURL: String?
    /// The message as it is now. The list read again afterwards carries only the newest messages.
    let onDeleted: (InstantMessage) -> Void
    let onChange: () async -> Void
    @State private var confirmingDelete = false
    @State private var action = WriteAction()
    @State private var starred: Bool?
    @State private var isHovering = false

    private static let avatar: CGFloat = 28
    /// A bubble never takes the whole column, so the two sides stay apart.
    private static let bubbleWidth: CGFloat = 520

    private var isMine: Bool { placement.isMine }
    private var isDeleted: Bool { message.isDeleted == true }
    private var isStarred: Bool { starred ?? message.isStarred ?? false }
    private var showsToolbar: Bool { isHovering && ParityGate.writes && !isDeleted }
    /// Received messages in a group carry the sender's picture beside the run.
    private var showsAvatarColumn: Bool { isGroup && !isMine }
    private var tone: RichTextTone { isMine && !isDeleted ? .onAccent : .page }
    private var ink: Color { tone == .onAccent ? Color(nsColor: RichTextLayout.Colors(.onAccent).text) : Color.text }
    private var inkMuted: Color { tone == .onAccent ? Color(nsColor: RichTextLayout.Colors(.onAccent).muted) : Color.textMuted }

    private var senderName: String { isMine ? String(localized: "You") : (message.createdByName ?? String(localized: "Unknown sender")) }

    /// What VoiceOver reads for the message: who, when, then the text, so meaning never rests on side or colour.
    private var spokenLabel: String {
        var parts = [senderName]
        if let date = message.created { parts.append(ThreadText.messageStamp(date)) }
        let head = parts.joined(separator: ", ")
        var body = isDeleted ? String(localized: "Deleted") : RichTextCache.preview(message.text ?? "")
        if body.isEmpty, let name = message.attachmentName { body = name }
        var label = body.isEmpty ? head : "\(head): \(body)"
        if isStarred { label += ". " + String(localized: "Starred") }
        return label
    }

    var body: some View {
        if message.isSystemMessage == true {
            systemLine
        } else {
            VStack(alignment: isMine ? .trailing : .leading, spacing: Space.s4) {
                if placement.startsGroup { header }
                HStack(alignment: .bottom, spacing: Space.s6) {
                    if showsAvatarColumn {
                        // The picture sits once per run, beside its first message.
                        if placement.startsGroup {
                            Avatar(name: message.createdByName, imageURL: imageURL, size: Self.avatar)
                                .accessibilityHidden(true)
                        } else {
                            Color.clear.frame(width: Self.avatar, height: 1)
                        }
                    }
                    if isMine {
                        Spacer(minLength: Space.s32)
                        toolbar
                        starMark
                    }
                    bubble
                    if !isMine {
                        starMark
                        toolbar
                        Spacer(minLength: Space.s32)
                    }
                }
                if confirmingDelete {
                    HStack(spacing: Space.s8) {
                        Text("Delete this message for everyone in the conversation?")
                            .font(Type.t12)
                            .foregroundStyle(Color.text)
                        ConfirmInPlace(confirmTitle: "Delete", onConfirm: { Task { await delete() } }, onCancel: {
                            withMotion(Motion.fast, reduceMotion: reduceMotion) { confirmingDelete = false }
                        })
                    }
                }
                if case .failed(let text) = action.phase { ErrorLine(text) }
            }
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .contextMenu {
                if ParityGate.writes, !isDeleted { contextActions }
            }
        }
    }

    /// The sender (received messages in a group only) and the time, quiet above a run.
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
            if isGroup, !isMine {
                Text(senderName)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(1)
            }
            if let date = message.created {
                Text(ThreadText.messageStamp(date))
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .help(date.formatted(date: .complete, time: .shortened))
            }
        }
        .padding(.leading, showsAvatarColumn ? Self.avatar + Space.s6 + Space.s4 : Space.s4)
        .padding(.trailing, isMine ? Space.s4 : 0)
        // VoiceOver hears both in the message's own label.
        .accessibilityHidden(true)
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            if isDeleted {
                Text("Deleted")
                    .font(Type.body.italic())
                    .foregroundStyle(Color.textMuted)
                    .accessibilityLabel(spokenLabel)
            } else if let text = message.text, !text.isBlank {
                RichTextView(html: text, tone: tone, hugsWidth: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spokenLabel)
            }
            if !isDeleted { attachment }
            if let link = message.link, let url = model.absoluteURL(link) {
                Link(message.linkTitle.flatMap { $0.isEmpty ? nil : $0 } ?? link, destination: url)
                    .font(Type.t12)
                    .foregroundStyle(ink)
                    .underline()
                    .environment(\.openURL, OpenURLAction { url in
                        navigation.openSiteLink(url) ? .handled : .systemAction
                    })
            }
        }
        .padding(.horizontal, Space.s12)
        .padding(.vertical, Space.s8)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
            if isDeleted {
                shape.strokeBorder(Color.border, lineWidth: 1)
            } else {
                shape.fill(isMine ? Color.accentFill : Color.raised)
            }
        }
        .frame(maxWidth: Self.bubbleWidth, alignment: isMine ? .trailing : .leading)
    }

    @ViewBuilder private var attachment: some View {
        let url = model.absoluteURL(message.attachmentUrl)
        let name = message.attachmentName.flatMap { $0.isBlank ? nil : $0 }
        if name != nil || url != nil {
            let title = name ?? String(localized: "Attachment")
            let state = model.downloadStates[AppModel.messageAttachmentKey(message.messageId)]
            let canOpen = if let url, let origin = model.site?.baseURL {
                ItslearningHosts.isHostedFile(url, site: origin)
            } else { false }
            let failed = if case .failed = state { true } else { state == .websiteOnly }
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(spacing: Space.s6) {
                    if canOpen {
                        Button {
                            Task { await model.openMessageAttachment(message, threadId: threadId) }
                        } label: {
                            attachmentLabel(title)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(state == .downloading)
                        .help("Open in Laer")
                    } else {
                        attachmentLabel(title)
                    }
                    if state == .downloading { Spinner() }
                    if let url, !canOpen || failed {
                        IconButton(Symbol.open, label: "Open on the website") { NSWorkspace.shared.open(url) }
                            .foregroundStyle(inkMuted)
                    }
                }
                if failed {
                    Text("The attachment couldn’t be opened in Laer.")
                        .font(Type.t12)
                        .foregroundStyle(inkMuted)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel((message.text ?? "").isBlank ? spokenLabel : title)
        }
    }

    private func attachmentLabel(_ title: String) -> some View {
        HStack(spacing: Space.s6) {
            Image(systemName: Symbol.file(extension: (title as NSString).pathExtension))
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(inkMuted)
                .accessibilityHidden(true)
            Text(title)
                .font(Type.t12)
                .foregroundStyle(ink)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var starMark: some View {
        if isStarred {
            Image(systemName: Symbol.star)
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(Color.textMuted)
                .padding(.bottom, Space.s8)
                .accessibilityHidden(true)
        }
    }

    /// Star and the rest of the actions, beside the bubble on its inner side. It stays in the
    /// accessibility tree and keeps its hit area at rest, so VoiceOver and a click that arrives with
    /// the pointer reach it; it only fades in visually on hover.
    @ViewBuilder private var toolbar: some View {
        if ParityGate.writes, !isDeleted {
            HStack(spacing: 0) {
                IconButton(Symbol.star, label: isStarred ? "Unstar" : "Star") { Task { await toggleStar() } }
                if canDelete {
                    IconButton(Symbol.trash, label: String(localized: "Delete…"), action: confirmDelete)
                }
            }
            .background(Color.stage, in: RoundedRectangle(cornerRadius: Radius.s))
            .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Color.border, lineWidth: 1))
            .opacity(showsToolbar ? 1 : 0)
            .motion(Motion.fast, value: showsToolbar)
        }
    }

    /// A notice from itslearning itself (someone joined, the thread was renamed): centred, no bubble.
    private var systemLine: some View {
        Text(RichTextCache.preview(message.text ?? ""))
            .font(Type.t12)
            .foregroundStyle(Color.textMuted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, Space.s4)
    }

    private var canDelete: Bool { message.canDelete != false }

    @ViewBuilder private var contextActions: some View {
        Button(isStarred ? "Unstar" : "Star") { Task { await toggleStar() } }
        if canDelete {
            Divider()
            Button("Delete…", role: .destructive, action: confirmDelete)
        }
    }

    private func confirmDelete() {
        withMotion(Motion.fast, reduceMotion: reduceMotion) { confirmingDelete = true }
    }

    private func toggleStar() async {
        let id = message.messageId
        var result: Bool?
        if await action.run({ result = try await model.write { try await $0.toggleMessageStar(messageId: id) }.isStarred }) {
            starred = result ?? !isStarred
        }
    }

    private func delete() async {
        let id = message.messageId
        let deleted = await action.run { _ = try await model.write { try await $0.deleteMessage(messageId: id) } }
        confirmingDelete = false
        guard deleted else { return }
        var gone = message
        gone.isDeleted = true
        onDeleted(gone)
        await onChange()
    }
}

private enum ThreadHeader {
    /// The 6pt unread dot sits in a fixed gutter; with its gap the gutter is 12, so a row's avatar
    /// (4 + 8 + 12) starts at the page inset.
    static let dot: CGFloat = 6
    static let gutter: CGFloat = 8
    static let dotGap: CGFloat = Space.s4
}

/// The reply field: one line tall, growing to about six; attach and Send share its row.
private struct ReplyComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    let threadId: Int
    let onSent: () async -> Void
    /// Lives in `Navigation`, keyed by thread, because the view is rebuilt for each conversation.
    private var text: String {
        get { navigation.replyDrafts[threadId] ?? "" }
        nonmutating set { navigation.replyDrafts[threadId] = newValue.isEmpty ? nil : newValue }
    }
    private var textBinding: Binding<String> { Binding(get: { text }, set: { text = $0 }) }
    /// The files and the send are kept with the text, so opening another conversation loses neither.
    private var compose: NewMessagesCompose { navigation.classicReplyCompose(for: threadId) }
    private var attachments: AttachmentDraft { compose.attachments }
    private var action: WriteAction { compose.action }

    private var canSend: Bool { compose.canSend(text: text) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            AttachmentList(draft: attachments).disabled(action.isRunning)
            MessageComposerBar(label: "Reply", text: textBinding, canSend: canSend, isSending: action.isRunning,
                               isReadingAttachments: attachments.isLoading,
                               onAttach: { Task { await attachments.pick() } }, onSend: { Task { await send() } })
            if case .failed(let message) = action.phase { ErrorLine(message) }
        }
        .padding(.top, Space.s12)
    }

    private func send() async {
        guard canSend else { return }
        let body = text
        // Closing the window meanwhile starts a new set of files, which this send must not clear.
        let attachments = attachments
        let parts = attachments.files.map(\.part)
        let threadId = threadId
        let sent = await action.run {
            _ = try await model.write {
                try await $0.sendMessage(text: body, threadId: threadId, attachments: parts)
            }
        }
        if sent {
            // Another reply may have been started in a new window meanwhile.
            if text == body { text = "" }
            attachments.clear()
            await onSent()
        }
    }
}
