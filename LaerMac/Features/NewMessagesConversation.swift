import LaerCore
import SwiftUI

/// One open conversation: header, transcript and the floating composer.
struct NewConversationView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.messagesAreNarrow) private var narrow
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @State private var transcript = NewMessagesTranscriptLoader()
    @State private var composerHeight: CGFloat = 60
    @State private var fit = NewMessagesTranscriptFit()
    /// The transcript's, with its scroll bar. Known before the first messages come.
    @State private var transcriptWidth: CGFloat = 0
    /// Fixed for the visit, so the New line does not vanish while the person reads.
    @State private var firstUnread: Int64?
    @State private var showsPeople = false
    @State private var sentScroll: Animation?
    @State private var rereads = 0
    @State private var windowIsFront = false
    /// The newest message `onChange` was told of.
    @State private var reported: Int64?
    /// The oldest message shown when earlier ones were asked for, and its row.
    @State private var readingAt: (id: Int64, row: String)?
    let thread: MessageThread
    let me: Int?
    /// Opened by keyboard in the list's place: the reply field takes the keyboard.
    var focusesReply = false
    /// Goes up when the person asks for what is new.
    var refreshes = 0
    let back: (() -> Void)?
    /// Something was read or sent; the newest message read so far.
    let onChange: (Int64?) async -> Void

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var compose: NewMessagesCompose { navigation.replyCompose(for: thread.threadId) }
    private var edge: CGFloat { narrow ? 0 : Space.pageEdge }
    private static let end = "messages.end"
    /// The rows built at once.
    private static let newest = "messages.newest"

    var body: some View {
        let title = NewMessagesText.title(thread, me: me, locale: locale)
        VStack(spacing: 0) {
            header(title: title)
                .background(tokens.canvas)
            transcriptView
        }
        .overlay(alignment: .bottom) {
            if ParityGate.writes {
                NewMessagesReplyField(
                    compose: compose, thread: thread, me: me, focusesOnAppear: focusesReply, send: send
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Messages with \(title)"))
        .task(id: thread) { transcript.show(thread, me: me) }
        .task(id: thread.threadId) { await read() }
        .task(id: rereads) { if rereads > 0 { await read() } }
        .onChange(of: refreshes) { rereads += 1 }
        .onFrontWindowChange { windowIsFront = $0 }
        .onChange(of: seenArrival) { _, message in if message != nil { rereads += 1 } }
        .onChange(of: unreadThoughRead) { _, message in
            if let message, message > reported ?? .min { Task { await report() } }
        }
        .onChange(of: me) { transcript.show(thread, me: me) }
        .onDisappear { navigation.flushReplyDrafts() }
        .modifier(NewMessagesUnsentReply(compose: compose))
    }

    private func read() async {
        transcript.show(thread, me: me)
        let id = thread.threadId
        let lastRead = thread.lastReadMessageId
        let isFirst = transcript.state.lastSuccess == nil
        await transcript.loadLatest(using: model, threadId: id)
        guard !Task.isCancelled else { return }
        if isFirst { firstUnread = NewMessagesTranscript.firstUnread(in: transcript.placements, after: lastRead) }
        // In a task of its own: reading again or leaving does not cut short what follows a conversation being read.
        if thread.hasUnread, transcript.state.phase == .idle { Task { await report() } }
    }

    /// A new message in the list while the person has this conversation in front of them, which reads it (decision 0036).
    private var seenArrival: Int64? {
        guard windowIsFront, !model.viewerIsFull, thread.hasUnread, let last = thread.lastMessage?.messageId,
              let read = transcript.newestRead, last > read else { return nil }
        return last
    }

    /// The list's newest message when the list calls it unread although it has been read here: a slow answer from
    /// before the read.
    private var unreadThoughRead: Int64? {
        guard thread.hasUnread, let last = thread.lastMessage?.messageId, let read = transcript.newestRead, last <= read
        else { return nil }
        return last
    }

    private func report() async {
        reported = transcript.newestRead
        await onChange(reported)
    }

    private func send(_ animation: Animation?) async {
        let id = thread.threadId
        let text = compose.replyText
        guard await compose.sendReply(text: text, threadId: id, using: model) else { return }
        firstUnread = nil
        await transcript.loadLatest(using: model, threadId: id, animation: animation) {
            sentScroll = animation
        }
        await report()
    }

    // MARK: Header

    private func header(title: String) -> some View {
        HStack(spacing: Space.s8) {
            if let back {
                NewMessagesBackButton(action: back)
            }
            if !narrow {
                NewMessagesBadge(badge: NewMessagesText.badge(thread, me: me, locale: locale), colorSeed: thread.threadId,
                                 size: 32)
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(title)
                    .font(NewUITokens.font(.subheading, .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = NewMessagesText.subtitle(thread, me: me, locale: locale) {
                    Text(subtitle).font(NewUITokens.font(.caption)).foregroundStyle(tokens.muted).lineLimit(1)
                }
            }
            Spacer(minLength: Space.s8)
            NewMessagesDiscardReply(compose: compose, discard: discardDraft)
            if NewMessagesText.isGroup(thread) {
                NewHomeButton(selected: showsPeople, radius: Radius.m, action: { showsPeople.toggle() }) {
                    Image(systemName: Symbol.people).symbolRenderingMode(.hierarchical).font(.system(size: GlyphSize.control)).foregroundStyle(tokens.muted)
                        .frame(width: Size.control, height: Size.control)
                }
                .help("People")
                .accessibilityLabel("Everyone in the conversation")
                .popover(isPresented: $showsPeople, arrowEdge: .bottom) { NewMessagesPeople(people: thread.participants ?? [], me: me) }
            }
        }
        .padding(.horizontal, edge)
        .frame(height: NewMessagesBackButton.barHeight)
    }

    private func discardDraft() {
        navigation.setRedesignedReplyDraft("", threadId: thread.threadId)
        compose.attachments.clear()
        compose.action.clearError()
    }

    // MARK: Transcript

    private var items: [NewMessagesTranscript.Item] {
        var calendar = calendar
        calendar.locale = locale
        return NewMessagesTranscript.items(
            transcript.placements, isGroup: NewMessagesText.isGroup(thread), firstUnread: firstUnread, calendar: calendar)
    }

    private var transcriptView: some View {
        let bottomClearance = ParityGate.writes ? composerHeight + 10 : 0
        let items = items
        let firstBuilt = NewMessagesTranscript.firstBuilt(items, from: transcript.builtFrom)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    older
                    if case .failed(let message) = transcript.state.phase, message != AppModel.signedOutMessage {
                        Text(message).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    if transcript.placements.isEmpty, transcript.state.lastSuccess != nil {
                        Text("No messages in this conversation")
                            .font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    NewMessagesRows {
                        ForEach(items[..<firstBuilt]) { stack($0, bottomClearance: bottomClearance) }
                        // One view of the lazy stack, so its rows are built together. Beside the lazy stack instead,
                        // they jump each time a row above them is measured.
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(items[firstBuilt...]) { stack($0, bottomClearance: bottomClearance) }
                        }
                        .id(Self.newest)
                    }
                    Color.clear.frame(height: bottomClearance).id(Self.end)
                        .accessibilityHidden(true)
                }
                .onGeometryChange(for: NewMessagesTranscriptFit.Content.self) { geometry in
                    let room = geometry.bounds(of: .scrollView)?.height ?? 0
                    return .init(height: geometry.size.height, room: room,
                                 beyond: geometry.frame(in: .scrollView).maxY - room)
                } action: { content in
                    go(to: fit.contentChanged(to: content), proxy)
                }
                .padding(.horizontal, edge)
                .frame(maxWidth: rowsWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentMargins(.top, NewMessagesTranscript.headerFadeHeight + NewMessagesTranscript.rowFadeDistance,
                            for: .scrollContent)
            .modifier(NewMessagesEndAnchor(fit: fit) { go(to: $0, proxy) })
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit.viewportHeight = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { transcriptWidth = $0 }
            .scrollIndicators(.automatic)
            .overlay(alignment: .top) {
                LinearGradient(colors: [tokens.canvas, tokens.canvas.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: NewMessagesTranscript.headerFadeHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: transcript.placements.last?.id, initial: true) { _, newest in
                guard newest != nil else { return }
                let animation = transcript.placements.last?.isMine == true ? sentScroll : nil
                sentScroll = nil
                go(to: fit.goesToEnd(with: animation), proxy)
            }
            // Once the earlier rows are in place: until then the message is still where it was.
            .onChange(of: transcript.placements.first?.id) { _, oldest in
                if let reading = readingAt, let oldest, oldest < reading.id {
                    // The lazy stack knows where its own views are, and not yet where the rows inside this one are.
                    let row = reading.id == transcript.builtFrom ? Self.newest : reading.row
                    fit.goesToRow(row)
                    go(to: .row(row), proxy)
                }
                readingAt = nil
            }
            .accessibilityIdentifier("messages.transcript")
        }
    }

    /// A scroll bar that always shows, as with a mouse, takes its room only after the first layout. The rows then all
    /// changed width, and a long conversation built hundreds of them again before it opened. So they leave the room at once.
    private var rowsWidth: CGFloat {
        guard transcript.builtFrom != nil, NSScroller.preferredScrollerStyle == .legacy, transcriptWidth > 0 else { return .infinity }
        return max(0, transcriptWidth - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
    }

    private func go(to target: NewMessagesTranscriptFit.Target?, _ proxy: ScrollViewProxy) {
        switch target {
        case .end: NewHomeInput.animate(fit.arrival) { proxy.scrollTo(Self.end, anchor: .bottom) }
        case .row(let row): proxy.scrollTo(row, anchor: .top)
        case nil: break
        }
    }

    @ViewBuilder private var older: some View {
        if transcript.isLoadingOlder {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
                .accessibilityLabel("Loading earlier messages")
        } else if let error = transcript.olderError {
            VStack(spacing: 6) {
                Text("Couldn’t load earlier messages.").font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                    .help(error)
                NewUIEmptyAction(title: "Try again", small: true) { Task { await loadOlder() } }
            }
            .frame(maxWidth: .infinity).padding(8)
        } else if transcript.hasMore {
            NewUIEmptyAction(title: "Load earlier messages", small: true) { Task { await loadOlder() } }
                .frame(maxWidth: .infinity).padding(8)
        }
    }

    private func loadOlder() async {
        // By the row's own identity in the list: that is found even for a row that is not built.
        readingAt = transcript.placements.first.map { ($0.id, NewMessagesTranscript.rowID(of: $0.message)) }
        await transcript.loadOlder(using: model, threadId: thread.threadId)
    }

    /// Only the message the person just sent moves in.
    private func transition(of item: NewMessagesTranscript.Item) -> AnyTransition {
        guard let sentScroll, case .message(let entry) = item, entry.placement.isMine, entry.id == transcript.placements.last?.id
        else { return .identity }
        return .offset(y: Space.s16).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottomTrailing))
            .animation(sentScroll)
    }

    /// One row as one view, whichever kind it is: a lazy stack would otherwise make every row to count their views.
    private func stack(_ item: NewMessagesTranscript.Item, bottomClearance: CGFloat) -> some View {
        let scrolls = fit.overflows
        return VStack(alignment: .leading, spacing: 0) { row(item) }
            .transition(transition(of: item))
            .visualEffect { view, geometry in
                let frame = geometry.frame(in: .scrollView)
                let height = geometry.bounds(of: .scrollView)?.height ?? 0
                return view.opacity(scrolls ? NewMessagesTranscript.rowOpacity(
                    frame: frame, visibleHeight: height, bottomClearance: bottomClearance
                ) : 1)
            }
    }

    @ViewBuilder private func row(_ item: NewMessagesTranscript.Item) -> some View {
        switch item {
        case .stamp(let date):
            Text(NewMessagesText.stamp(date, calendar: calendar, locale: locale))
                .font(NewUITokens.font(.caption, .medium))
                .foregroundStyle(tokens.muted)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.top, Space.s16)
                .padding(.bottom, Space.s8)
                .help(date.formatted(date: .complete, time: .shortened))
        case .newDivider:
            HStack(spacing: Space.s8) {
                Rectangle().fill(tokens.text.opacity(0.22)).frame(height: 0.5)
                Text("New").font(NewUITokens.font(.caption, .semibold))
                Rectangle().fill(tokens.text.opacity(0.22)).frame(height: 0.5)
            }
            .padding(.top, Space.s16)
            .padding(.bottom, Space.s2)
            .accessibilityElement(children: .combine)
        case .notice(let message):
            Text(RichTextCache.preview(message.text ?? ""))
                .font(NewUITokens.font(.secondary))
                .foregroundStyle(tokens.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 40)
        case .message(let entry):
            let _ = NewMessageBubble.note(.made)
            NewMessageBubble(
                entry: entry, threadId: thread.threadId, imageURL: thread.senderImageURLString(for: entry.placement.message),
                work: transcript.work(for: entry.id), changed: transcript.changed,
                onChange: {
                    await transcript.loadLatest(using: model, threadId: thread.threadId)
                    await report()
                }
            )
            .padding(.top, entry.position == .first || entry.position == .only ? 8 : 2)
        }
    }
}

// MARK: - What follows the reply being typed

// Views of their own, so a key in the reply redraws these and not the conversation.

private struct NewMessagesReplyField: View {
    @Environment(Navigation.self) private var navigation
    @Environment(\.locale) private var locale
    let compose: NewMessagesCompose
    let thread: MessageThread
    let me: Int?
    let focusesOnAppear: Bool
    let send: (Animation?) async -> Void

    var body: some View {
        let id = thread.threadId
        // Making a binding already reads its value, so it is made here and not in the conversation.
        let text = Binding(
            get: { navigation.replyCompose(for: id).replyText },
            set: { navigation.setRedesignedReplyDraft($0, threadId: id) }
        )
        NewMessagesComposer(
            compose: compose, text: text, placeholder: NewMessagesText.placeholder(thread, me: me, locale: locale),
            sendLabel: NewMessagesText.recipients(thread, me: me, locale: locale),
            draftSaveFailed: navigation.replyDraftSaveFailed, focusesOnAppear: focusesOnAppear, send: send
        )
    }
}

private struct NewMessagesDiscardReply: View {
    let compose: NewMessagesCompose
    let discard: () -> Void

    var body: some View {
        if !compose.replyText.isEmpty || !compose.attachments.files.isEmpty {
            NewMessagesDiscardButton(action: discard)
                .disabled(compose.action.isRunning || compose.attachments.isLoading)
                .help("Clear this reply and its files")
        }
    }
}

private struct NewMessagesUnsentReply: ViewModifier {
    @Environment(Navigation.self) private var navigation
    let compose: NewMessagesCompose

    func body(content: Content) -> some View {
        content.unsentDraft((navigation.replyDraftSaveFailed && !compose.replyText.isBlank) || !compose.attachments.files.isEmpty)
    }
}

// MARK: - Where the transcript is scrolled to

/// The messages' rows. There can be hundreds, so only those near the screen are built.
private struct NewMessagesRows<Rows: View>: View {
    @ViewBuilder let rows: Rows

    var body: some View {
        if #available(macOS 15, *) {
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        } else {
            // See NewMessagesEndAnchor.
            VStack(alignment: .leading, spacing: 0) { rows }
        }
    }
}

/// Opens at the newest message, and keeps a short conversation at the bottom.
///
/// Not also on every change of height, as the plain anchor does: lazy rows change it as they are built and measured,
/// and each time it could throw a person reading further up back to the end. `NewMessagesTranscriptFit` says when to
/// stay at the end. macOS 14 has only the plain anchor, so there all rows are built.
private struct NewMessagesEndAnchor: ViewModifier {
    let fit: NewMessagesTranscriptFit
    let go: (NewMessagesTranscriptFit.Target?) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .alignment)
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .tracking, .interacting: fit.personScrolls()
                    case .decelerating: fit.glides()
                    case .idle: go(fit.scrollEnded())
                    default: break
                    }
                }
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

/// How the messages sit in their room. The heights change all the time while scrolling, as rows are built and
/// measured; only a change of `overflows` redraws the conversation.
@MainActor
@Observable
final class NewMessagesTranscriptFit {
    struct Content: Equatable {
        var height: CGFloat = 0
        /// What the window leaves for it.
        var room: CGFloat = 0
        /// How much of it is below the room.
        var beyond: CGFloat = 0

        /// How much of it is above the room.
        var above: CGFloat { height - room - beyond }
    }

    /// Zero until measured, which counts as "fits" so rows are never drawn faded by a guess.
    @ObservationIgnored private var content = Content() { didSet { update() } }
    @ObservationIgnored var viewportHeight: CGFloat = 0 { didSet { update() } }
    /// Whether the messages are taller than their room.
    private(set) var overflows = false

    /// The person is at the end, so it stays in view when the messages or their room change height.
    @ObservationIgnored private var followsEnd = true
    /// The motion a message is arriving with, until the end is reached.
    @ObservationIgnored private(set) var arrival: Animation?
    /// How far from the end still counts as being there.
    private static let reach: CGFloat = 8

    enum Target: Equatable { case end, row(String) }
    /// The row being scrolled to while the heights settle. The lazy stack first guesses the rows it has not built, and
    /// a guess too tall stops the scroll at the end. It is repeated from there, once the heights are known.
    @ObservationIgnored private var row: String?
    @ObservationIgnored private var changes = 0

    /// What moves the list: nothing or the app, the person's hand, or the glide after they let go of a trackpad.
    private enum Mover { case none, person, glide }
    @ObservationIgnored private var mover = Mover.none
    /// How far up the person has moved since they took hold, or since a new message came meanwhile. Added up, because
    /// one step of a slow scroll is less than a point.
    @ObservationIgnored private var movedUp: CGFloat = 0
    /// A new message came during the person's scroll. A scroll asked for then is taken along when theirs comes to rest,
    /// a moment after the last move: it never starts, or stops where the end was before the message. So it waits.
    @ObservationIgnored private var endIsAwaited = false

    /// A new message is to be scrolled to: now, or when the person's own scroll has ended.
    func goesToEnd(with animation: Animation?) -> Target? {
        followsEnd = true
        arrival = animation
        row = nil
        movedUp = 0
        endIsAwaited = mover != .none
        return endIsAwaited ? nil : .end
    }

    /// A row further up is being scrolled to.
    func goesToRow(_ row: String) {
        followsEnd = false
        arrival = nil
        self.row = row
        settle()
    }

    /// The row is reached when nothing has changed for a turn of the main queue.
    private func settle() {
        changes += 1
        let seen = changes
        DispatchQueue.main.async { DispatchQueue.main.async { [self] in
            guard row != nil, changes == seen else { return }
            row = nil
            followsEnd = content.beyond <= Self.reach
        } }
    }

    /// The person took hold of the transcript, which also ends a scroll under way. Where they leave it counts.
    /// Resting on it and then moving is reported twice, and is one hold.
    func personScrolls() {
        guard mover != .person else { return }
        mover = .person
        movedUp = 0
        endIsAwaited = false
        arrival = nil
        row = nil
        followsEnd = content.beyond <= Self.reach
    }

    /// The person let go of the trackpad while the list was moving.
    func glides() {
        mover = .glide
    }

    /// A scroll came to rest: the way to a message that came during the person's own is taken now, unless they left.
    func scrollEnded() -> Target? {
        let goes = endIsAwaited && followsEnd && content.beyond > Self.reach
        mover = .none
        endIsAwaited = false
        return goes ? .end : nil
    }

    /// What is to be scrolled to now, if anything.
    func contentChanged(to new: Content) -> Target? {
        let old = content
        content = new
        let resized = abs(new.height - old.height) + abs(new.room - old.room)
        if let row {
            settle()
            return resized > 0 && old.beyond <= Self.reach ? .row(row) : nil
        }
        if new.beyond <= Self.reach {
            followsEnd = true
            arrival = nil
            movedUp = 0
        } else if hasLeft(from: old, to: new, resized: resized) {
            followsEnd = false
            arrival = nil
        }
        // On macOS 14 the anchor does it.
        guard #available(macOS 15, *) else { return nil }
        return followsEnd && !endIsAwaited && resized > 0 && new.beyond > 0 ? .end : nil
    }

    /// The person scrolled up, away from the end.
    private func hasLeft(from old: Content, to new: Content, resized: CGFloat) -> Bool {
        let up = old.above - new.above
        // By keys or VoiceOver: up by more than the heights explain.
        guard mover != .none else { return up > resized + 1 }
        // A glide from before the new message is no decision to stay away from it.
        if mover == .glide, endIsAwaited { return false }
        // Only shorter messages or more room move the list up by themselves.
        movedUp += max(0, up - max(0, old.height - new.height) - max(0, new.room - old.room))
        return movedUp > 1
    }

    private func update() {
        let now = NewMessagesTranscript.overflows(
            contentHeight: content.height, viewportHeight: viewportHeight,
            insetsHeight: NewMessagesTranscript.headerFadeHeight + NewMessagesTranscript.rowFadeDistance)
        if now != overflows { overflows = now }
    }
}

// MARK: - People

private struct NewMessagesPeople: View {
    @Environment(\.colorScheme) private var scheme
    let people: [ParityPerson]
    let me: Int?

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                    HStack(spacing: 10) {
                        Avatar(name: person.fullName, imageURL: person.imageURLString, size: 28,
                               colors: tokens.messageAvatar(for: Avatar.tintSeed(person.fullName)))
                        Text(person.fullName ?? String(localized: "Unknown name"))
                            .font(NewUITokens.font(.menu))
                            .lineLimit(1)
                        if let me, person.personId == me {
                            Text("You").font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
                }
            }
            .padding(6)
        }
        .frame(width: 260, height: min(320, CGFloat(people.count) * 38 + 12))
        .foregroundStyle(tokens.text)
        .accessibilityLabel("Everyone in the conversation")
    }
}
