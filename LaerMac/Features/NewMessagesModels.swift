import Foundation
import LaerCore
import SwiftUI

/// The reply and new-message field's writes. Each send is one explicit action: it runs once, keeps
/// the draft on failure and is never retried or queued.
@MainActor
@Observable
final class NewMessagesCompose {
    var attachments: AttachmentDraft
    /// The reply being typed. Kept here, not in the shared drafts, so typing does not redraw the thread list.
    var replyText = ""
    let action: WriteAction

    init(action: WriteAction = WriteAction(), missingFiles: [String] = []) {
        self.action = action
        attachments = AttachmentDraft(missing: missingFiles)
    }

    /// `recipients` is how many a new message has; a reply gives none.
    func canSend(text: String, recipients: Int? = nil) -> Bool {
        guard !action.isRunning, !attachments.isLoading, recipients != 0 else { return false }
        return !text.isBlank || !attachments.files.isEmpty
    }

    /// Sends into an existing conversation and clears the sent draft after confirmation.
    func sendReply(text: String, threadId: Int, using model: AppModel) async -> Bool {
        guard canSend(text: text) else { return false }
        let drafts = model.account?.drafts
        let parts = attachments.files.map(\.part)
        let sent = await action.run {
            // Before it goes: after a crash its draft must say that it may have gone.
            drafts?.flush()
            _ = try await model.write { try await $0.sendMessage(text: text, threadId: threadId, attachments: parts) }
        }
        if sent {
            attachments.clear()
            drafts?.forget(.reply(text, threadId: threadId), current: model.account?.drafts)
        } else {
            drafts?.flush()
        }
        return sent
    }
}

/// An unsent new message: who it is for, the text and the files. `AccountDrafts` keeps the one there is.
@MainActor
@Observable
final class NewMessageDraft {
    /// What is kept on this Mac between launches.
    struct Saved: Codable, Equatable {
        var recipients: [Recipient]
        var text: String
        /// The names of its files. The files themselves last only until Laer quits.
        var files: [String]?
    }

    private(set) var recipients: [Recipient]
    var text: String
    let compose: NewMessagesCompose
    /// The site has it. What still shows while its conversation loads is no longer a draft to keep.
    private var hasGone = false

    init(_ saved: Saved? = nil, action: WriteAction = WriteAction()) {
        compose = NewMessagesCompose(action: action, missingFiles: saved?.files ?? [])
        recipients = saved?.recipients ?? []
        text = saved?.text ?? ""
    }

    var saved: Saved? {
        guard !hasGone, hasContent else { return nil }
        let files = compose.attachments.names
        return Saved(recipients: recipients, text: text, files: files.isEmpty ? nil : files)
    }

    var hasContent: Bool {
        !text.isBlank || !recipients.isEmpty || !compose.attachments.names.isEmpty
    }

    /// Who it goes to is fixed once it is on its way.
    func add(_ person: Recipient) {
        guard !compose.action.isRunning, !recipients.contains(where: { $0.id == person.id }) else { return }
        recipients.append(person)
    }

    func remove(_ person: Recipient) {
        guard !compose.action.isRunning else { return }
        recipients.removeAll { $0.id == person.id }
    }

    /// Sends it once and empties it only when it went; the new conversation's id on success. `settling` runs before the
    /// send counts as finished, so it stays on screen until its conversation can take its place. The saved copy goes as
    /// soon as the site has the message, so quitting then never brings it back as unsent.
    func send(using model: AppModel, settling: () async -> Void = {}) async -> Int? {
        guard compose.canSend(text: text, recipients: recipients.count), let copy = saved else { return nil }
        let drafts = model.account?.drafts
        let people = recipients.map(\.recipientId), parts = compose.attachments.files.map(\.part)
        var threadId: Int?
        let sent = await compose.action.run {
            drafts?.flush()
            threadId = try await model.write { [text = copy.text] in
                try await $0.sendMessage(text: text, toPersonIds: people, attachments: parts).threadId
            }
            hasGone = true
            drafts?.forget(.newMessage(copy), current: model.account?.drafts)
            await settling()
        }
        hasGone = false
        guard sent else {
            drafts?.flush()
            return nil
        }
        reset()
        return threadId
    }

    /// Does nothing while it is being sent: what may still fail is not thrown away.
    func reset() {
        guard !compose.action.isRunning else { return }
        empty()
        compose.action.clearError()
    }

    func empty() {
        recipients = []
        text = ""
        compose.attachments.clear()
    }
}

/// One conversation's messages: those embedded in the listing at once, the newest page from the site
/// and earlier pages on request. A failed read never removes what is already shown.
@MainActor
@Observable
final class NewMessagesTranscriptLoader {
    private(set) var placements: [MessagePlacement] = []
    private(set) var hasMore = false
    private(set) var state = CollectionState()
    private(set) var olderError: String?
    private(set) var isLoadingOlder = false

    private var embedded: [InstantMessage] = []
    private var history: [Int64: InstantMessage] = [:]
    /// The messages read without a gap, from the oldest to the newest. While there are earlier ones to load, nothing
    /// from before them shows: what lies between is not known.
    private var unbroken: ClosedRange<Int64>?
    private var me: Int?
    private var threadId: Int?
    /// The one the conversation was first read in.
    private var session: CollectionSession?
    /// Reads can end in another order than they began, and one begun before a star or a delete still carries the
    /// message as it was. So each message keeps the number of the read it came from, or of the first read after the
    /// person changed it, and an earlier read never replaces it.
    private var readNumbers: [Int64: Int] = [:]
    private var pageReads = 0
    /// Messages the person starred or deleted here. The list's own copy has no such number, so it never replaces these.
    private var changedHere: Set<Int64> = []

    /// What the pages' texts read as, by their HTML. The shared cache lets go of them when it is full or memory is short,
    /// and a row built without its text grows once it is read again, which moves the message being read.
    @ObservationIgnored private(set) var texts: [String: [RichBlock]] = [:]
    @ObservationIgnored private var works: [Int64: NewMessageWork] = [:]
    /// The first of the messages whose rows are all built at once; nil while that is every message.
    @ObservationIgnored private(set) var builtFrom: Int64?

    static let pageSize = 30

    func work(for id: Int64) -> NewMessageWork {
        if let work = works[id] { return work }
        let work = NewMessageWork()
        works[id] = work
        return work
    }

    /// The newest message a read of this conversation has brought, so what the list alone knows of stays unread.
    var newestRead: Int64? { history.keys.max() }

    /// Shows what the listing already carries and forgets another conversation's messages.
    func show(_ thread: MessageThread, me: Int?) {
        if threadId != thread.threadId {
            threadId = thread.threadId
            session = nil
            history = [:]
            unbroken = nil
            readNumbers = [:]
            changedHere = []
            texts = [:]
            works = [:]
            builtFrom = nil
            placements = []
            hasMore = false
            state = CollectionState()
            olderError = nil
            isLoadingOlder = false
        }
        self.me = me
        embedded = (([thread.lastMessage].compactMap { $0 }) + (thread.recentMessages?.items ?? []))
            .map { changedHere.contains($0.id) ? history[$0.id] ?? $0 : $0 }
        for message in embedded where history[message.id] != nil { history[message.id] = message }
        rebuild()
    }

    /// `showsSent` runs just before a new message of the person's own shows.
    func loadLatest(using model: AppModel, threadId id: Int, showsSent: () -> Void = {}) async {
        guard !Task.isCancelled else { return }
        state.phase = .loading
        switch await fetchPage(using: model, threadId: id, before: nil) {
        case .success(let list):
            join(list)
            state = CollectionState(phase: .idle, lastSuccess: Date())
            let updated = shown
            if let newest = updated.last, newest.isMine, newest.id != placements.last?.id { showsSent() }
            // A sent message takes its room at once; its row and the scroll to it have the motion. With room that grows,
            // the scroll ends where the end was before, and the message stays behind the reply field.
            place(updated)
        case .failure(let error):
            state.phase = .failed(model.message(for: error))
        case nil:
            if threadId == id, state.phase == .loading { state.phase = .idle }
        }
    }

    /// Adds the newest page. It says whether there are earlier messages only where it reaches further back than what
    /// has been read; where it does not reach that far, the older pages are to be loaded again from here.
    private func join(_ page: MessageList) {
        let ids = page.messages.map(\.id)
        guard let first = ids.min(), let last = ids.max() else {
            if unbroken == nil { hasMore = page.hasMore }
            return
        }
        if let read = unbroken {
            // A slow answer from before the messages read since.
            guard last >= read.lowerBound else { return }
            if page.hasMore, first > read.upperBound {
                unbroken = first...last
                hasMore = true
            } else {
                hasMore = page.hasMore && (first <= read.lowerBound || hasMore)
                unbroken = min(first, read.lowerBound)...max(last, read.upperBound)
            }
        } else {
            unbroken = first...last
            hasMore = page.hasMore
        }
        for message in page.messages { history[message.id] = message }
    }

    /// A message the person just starred or deleted. It may be on an earlier page, which is not read again for it.
    func changed(_ message: InstantMessage) {
        readNumbers[message.id] = pageReads
        changedHere.insert(message.id)
        history[message.id] = message
        if let index = embedded.firstIndex(where: { $0.id == message.id }) { embedded[index] = message }
        rebuild()
    }

    func loadOlder(using model: AppModel, threadId id: Int) async {
        guard !Task.isCancelled, hasMore, !isLoadingOlder, let cursor = unbroken?.lowerBound ?? placements.first?.id else { return }
        isLoadingOlder = true
        olderError = nil
        defer { if threadId == id { isLoadingOlder = false } }
        switch await fetchPage(using: model, threadId: id, before: cursor) {
        case .success(let list):
            // The newest page may meanwhile have left a gap above this one.
            let read = unbroken ?? cursor...cursor
            guard read.lowerBound <= cursor else { return }
            let page = list.messages.filter { $0.id < cursor }
            for message in page { history[message.id] = message }
            hasMore = list.hasMore && !page.isEmpty
            unbroken = min(read.lowerBound, page.map(\.id).min() ?? cursor)...read.upperBound
            rebuild()
        case .failure(let error):
            olderError = model.message(for: error)
        case nil:
            break
        }
    }

    /// Reads one page and drops the result if the task was cancelled or another conversation opened. Reads nothing once
    /// another account is signed in, as after a send that ends that late: reading marks the conversation read.
    private func fetchPage(using model: AppModel, threadId id: Int, before: Int64?) async -> Result<MessageList, any Error>? {
        let session = self.session ?? CollectionSession(model)
        self.session = session
        guard !session.isLeftBehind(in: model) else { return nil }
        let size = Self.pageSize
        let read = pageReads
        pageReads += 1
        do {
            // A read already under way may have begun before the person sent, starred or deleted something, so none
            // is ever joined.
            var list = try await model.fetch(key: "messages-\(id)-\(UUID())") {
                try await $0.messages(threadId: id, before: before, pageSize: size)
            }
            // Rows are built as they scroll into view. With their text read beforehand they have their full height
            // at once, and what is being read stays where it is.
            var texts: [String: [RichBlock]] = [:]
            for text in list.messages.compactMap(\.text) {
                texts[text] = await RichTextCache.loadBlocks(text, key: RichTextCache.key(for: text))
            }
            guard !Task.isCancelled, threadId == id else { return nil }
            self.texts.merge(texts) { _, new in new }
            model.account?.people.meet(PeopleColors.senders(list.messages, me: me))
            for (index, message) in list.messages.enumerated() {
                if read >= readNumbers[message.id, default: 0] {
                    readNumbers[message.id] = read
                } else if let newer = history[message.id] {
                    list.messages[index] = newer
                }
            }
            return .success(list)
        } catch is CancellationError {
            return nil
        } catch {
            guard threadId == id else { return nil }
            return .failure(error)
        }
    }

    private func rebuild() { place(shown) }

    private func place(_ updated: [MessagePlacement]) {
        builtFrom = NewMessagesTranscript.builtFrom(builtFrom, shown: updated.map(\.id), before: placements.map(\.id))
        placements = updated
    }

    private var shown: [MessagePlacement] {
        let first = hasMore ? unbroken?.lowerBound ?? .min : .min
        return MessagePlacement.transcript(embedded: embedded.filter { $0.id >= first }, history: history.filter { $0.key >= first }, me: me)
    }
}
