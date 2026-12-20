import LaerCore
import SwiftUI

/// One open conversation: header, transcript and the floating composer.
struct NewConversationView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @State private var transcript = NewMessagesTranscriptLoader()
    @State private var composerHeight: CGFloat = 60
    /// Sizes of the messages and of the transcript's viewport. Zero until measured, which counts as "fits" so rows
    /// are never drawn faded by a guess.
    @State private var contentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    /// Fixed for the visit, so the New line does not vanish while the person reads.
    @State private var firstUnread: Int64?
    @State private var showsPeople = false
    @State private var sentScroll: Animation?
    let thread: MessageThread
    let me: Int?
    /// Opened by keyboard in the list's place: the reply field takes the keyboard.
    var focusesReply = false
    let back: (() -> Void)?
    let onChange: () async -> Void

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var compose: NewMessagesCompose { navigation.replyCompose(for: thread.threadId) }
    private static let end = "messages.end"

    private var draft: Binding<String> {
        let id = thread.threadId
        return Binding(
            get: { navigation.replyCompose(for: id).replyText },
            set: { navigation.setRedesignedReplyDraft($0, threadId: id) }
        )
    }

    var body: some View {
        let title = NewMessagesText.title(thread, me: me, locale: locale)
        VStack(spacing: 0) {
            header(title: title)
                .background(tokens.canvas)
            transcriptView
        }
        .overlay(alignment: .bottom) {
            if ParityGate.writes {
                NewMessagesComposer(
                    compose: compose, text: draft, placeholder: NewMessagesText.placeholder(thread, me: me, locale: locale),
                    sendLabel: NewMessagesText.recipients(thread, me: me, locale: locale),
                    draftSaveFailed: navigation.replyDraftSaveFailed, focusesOnAppear: focusesReply
                ) { animation in
                    await send(animation)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Messages with \(title)"))
        .task(id: thread) { transcript.show(thread, me: me) }
        .task(id: thread.threadId) { await open() }
        .onChange(of: me) { transcript.show(thread, me: me) }
        .onDisappear { navigation.flushReplyDrafts() }
        .onChange(of: thread.threadId) { navigation.flushReplyDrafts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            navigation.flushReplyDrafts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            navigation.flushReplyDrafts()
        }
        .unsentDraft((navigation.replyDraftSaveFailed && !draft.wrappedValue.isBlank) || !compose.attachments.files.isEmpty)
    }

    private func open() async {
        transcript.show(thread, me: me)
        let id = thread.threadId
        let lastRead = thread.lastReadMessageId
        await transcript.loadLatest(using: model, threadId: id)
        guard !Task.isCancelled, id == thread.threadId else { return }
        firstUnread = NewMessagesTranscript.firstUnread(in: transcript.placements, after: lastRead)
        if thread.hasUnread { await onChange() }
    }

    private func send(_ animation: Animation?) async {
        let id = thread.threadId
        let text = draft.wrappedValue
        guard await compose.sendReply(text: text, threadId: id, using: model) else { return }
        firstUnread = nil
        await transcript.loadLatest(using: model, threadId: id, afterSend: animation) {
            sentScroll = animation
        }
        await onChange()
    }

    // MARK: Header

    private func header(title: String) -> some View {
        HStack(spacing: Space.s8) {
            if let back {
                NewMessagesBackButton(action: back)
            }
            NewMessagesBadge(badge: NewMessagesText.badge(thread, me: me, locale: locale), colorSeed: thread.threadId,
                             size: 32)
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
            if !draft.wrappedValue.isEmpty || !compose.attachments.files.isEmpty {
                // Named in words: a lone trash glyph, the same as a message's Delete, read as deleting the conversation.
                NewHomeButton(radius: Radius.m, action: discardDraft) {
                    Text("Discard draft")
                        .font(NewUITokens.font(.secondary, .medium))
                        .foregroundStyle(tokens.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, Space.s8)
                        .frame(height: Size.control)
                }
                .disabled(compose.action.isRunning || compose.attachments.isLoading)
                .help("Clear this reply and its files")
            }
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
        .padding(.horizontal, Space.pageEdge)
        .frame(height: NewMessagesBackButton.barHeight)
    }

    private func discardDraft() {
        draft.wrappedValue = ""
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
        let scrolls = NewMessagesTranscript.overflows(
            contentHeight: contentHeight, viewportHeight: viewportHeight,
            insetsHeight: NewMessagesTranscript.headerFadeHeight + NewMessagesTranscript.rowFadeDistance)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    older(proxy)
                    if case .failed(let message) = transcript.state.phase, message != AppModel.signedOutMessage {
                        Text(message).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    if transcript.placements.isEmpty, transcript.state.lastSuccess != nil {
                        Text("No messages in this conversation")
                            .font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    ForEach(items) { item in
                        row(item)
                            .visualEffect { view, geometry in
                                let frame = geometry.frame(in: .scrollView)
                                let height = geometry.bounds(of: .scrollView)?.height ?? 0
                                return view.opacity(scrolls ? NewMessagesTranscript.rowOpacity(
                                    frame: frame, visibleHeight: height, bottomClearance: bottomClearance
                                ) : 1)
                            }
                    }
                    Color.clear.frame(height: bottomClearance).id(Self.end)
                        .accessibilityHidden(true)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .padding(.horizontal, Space.pageEdge)
                .frame(maxWidth: .infinity)
            }
            .contentMargins(.top, NewMessagesTranscript.headerFadeHeight + NewMessagesTranscript.rowFadeDistance,
                            for: .scrollContent)
            .defaultScrollAnchor(.bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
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
                NewHomeInput.animate(animation) { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .accessibilityIdentifier("messages.transcript")
        }
    }

    @ViewBuilder private func older(_ proxy: ScrollViewProxy) -> some View {
        if transcript.isLoadingOlder {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
                .accessibilityLabel("Loading earlier messages")
        } else if let error = transcript.olderError {
            VStack(spacing: 6) {
                Text("Couldn’t load earlier messages.").font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                    .help(error)
                NewUIEmptyAction(title: "Try again", small: true) { Task { await loadOlder(proxy) } }
            }
            .frame(maxWidth: .infinity).padding(8)
        } else if transcript.hasMore {
            NewUIEmptyAction(title: "Load earlier messages", small: true) { Task { await loadOlder(proxy) } }
                .frame(maxWidth: .infinity).padding(8)
        }
    }

    private func loadOlder(_ proxy: ScrollViewProxy) async {
        let anchor = transcript.placements.first?.id
        await transcript.loadOlder(using: model, threadId: thread.threadId)
        if let anchor { proxy.scrollTo(anchor, anchor: .top) }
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
            NewMessageBubble(
                entry: entry, threadId: thread.threadId, imageURL: thread.senderImageURLString(for: entry.placement.message),
                onChange: {
                    await transcript.loadLatest(using: model, threadId: thread.threadId)
                    await onChange()
                }
            )
            .transition(entry.placement.isMine && entry.id == transcript.placements.last?.id
                        ? .offset(y: Space.s16).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottomTrailing))
                        : .identity)
            .padding(.top, entry.position == .first || entry.position == .only ? 8 : 2)
            .id(entry.id)
        }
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
