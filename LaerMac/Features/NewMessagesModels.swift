import Foundation
import LaerCore
import SwiftUI

/// The reply and new-message field's writes. Each send is one explicit action: it runs once, keeps
/// the draft on failure and is never retried or queued.
@MainActor
@Observable
final class NewMessagesCompose {
    var attachments = AttachmentDraft()
    /// The reply being typed. Kept here, not in the shared drafts, so typing does not redraw the thread list.
    var replyText = ""
    let action = WriteAction()

    func canSend(text: String, recipients: Int = 0, needsRecipient: Bool = false) -> Bool {
        guard !action.isRunning, !attachments.isLoading else { return false }
        if needsRecipient, recipients == 0 { return false }
        return !text.isBlank || !attachments.files.isEmpty
    }

    /// Sends into an existing conversation and clears the sent draft after confirmation.
    func sendReply(text: String, threadId: Int, using model: AppModel) async -> Bool {
        guard canSend(text: text) else { return false }
        let session = CollectionSession(model)
        let parts = attachments.files.map(\.part)
        let sent = await action.run {
            _ = try await model.write { try await $0.sendMessage(text: text, threadId: threadId, attachments: parts) }
        }
        if sent {
            attachments.clear()
            let navigation = model.navigation
            if session.matches(model), navigation.replyCompose(for: threadId).replyText == text {
                navigation.setRedesignedReplyDraft("", threadId: threadId)
            }
        }
        return sent
    }

    /// Starts a conversation with `people`; the new conversation's id on success. `settling` runs before the send
    /// counts as finished, so the message stays on screen until its conversation can take its place.
    func sendNew(
        text: String, to people: [Int], using model: AppModel, settling: () async -> Void = {}
    ) async -> Int? {
        guard canSend(text: text, recipients: people.count, needsRecipient: true) else { return nil }
        let parts = attachments.files.map(\.part)
        var threadId: Int?
        let sent = await action.run {
            threadId = try await model.write {
                try await $0.sendMessage(text: text, toPersonIds: people, attachments: parts).threadId
            }
            await settling()
        }
        guard sent else { return nil }
        attachments.clear()
        return threadId
    }
}

/// An unsent new message: who it is for, the text and the files. `Navigation` keeps the one there is.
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
    let compose = NewMessagesCompose()
    /// Files it had when Laer quit, to be attached again.
    private(set) var missingFiles: [String]
    /// The site has it. What still shows while its conversation loads is no longer a draft to keep.
    private var hasGone = false

    /// Where its account keeps it.
    @ObservationIgnored private let file: URL?

    init(_ saved: Saved? = nil, file: URL? = nil) {
        self.file = file
        recipients = saved?.recipients ?? []
        text = saved?.text ?? ""
        missingFiles = saved?.files ?? []
    }

    var saved: Saved? {
        guard !hasGone, hasContent else { return nil }
        let files = missingFiles + compose.attachments.files.map(\.name)
        return Saved(recipients: recipients, text: text, files: files.isEmpty ? nil : files)
    }

    var hasContent: Bool {
        !text.isBlank || !recipients.isEmpty || !compose.attachments.files.isEmpty || !missingFiles.isEmpty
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

    /// Forgets the reminder for each file just attached. Two files from different folders can share a name, so each
    /// one answers for one reminder, once.
    func attachedFilesChanged(from old: [String], to names: [String]) {
        var added = names
        for name in old {
            if let index = added.firstIndex(of: name) { added.remove(at: index) }
        }
        for name in added {
            if let index = missingFiles.firstIndex(of: name) { missingFiles.remove(at: index) }
        }
    }

    /// Sends it once and empties it only when it went; the new conversation's id on success. The saved copy goes as
    /// soon as the site has the message, so quitting then never brings it back as unsent.
    func send(using model: AppModel, settling: () async -> Void = {}) async -> Int? {
        guard !compose.action.isRunning else { return nil }
        let copy = saved
        let sent = await compose.sendNew(text: text, to: recipients.map(\.recipientId), using: model) {
            hasGone = true
            if let copy { model.navigation.forgetSentMessage(copy, keptAt: file) }
            await settling()
        }
        hasGone = false
        guard let sent else { return nil }
        reset()
        return sent
    }

    /// Does nothing while it is being sent: what may still fail is not thrown away.
    func reset() {
        guard !compose.action.isRunning else { return }
        recipients = []
        text = ""
        missingFiles = []
        compose.attachments.clear()
        compose.action.clearError()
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
    private var me: Int?
    private var threadId: Int?
    /// Reads can end in another order than they began, and one begun before a star or a delete still carries the
    /// message as it was. So each message keeps the number of the read it came from, or of the first read after the
    /// person changed it, and an earlier read never replaces it.
    private var readNumbers: [Int64: Int] = [:]
    private var pageReads = 0
    /// Messages the person starred or deleted here. The list's own copy has no such number, so it never replaces these.
    private var changedHere: Set<Int64> = []

    static let pageSize = 30

    /// The newest message a read of this conversation has brought, so what the list alone knows of stays unread.
    var newestRead: Int64? { history.keys.max() }

    /// Shows what the listing already carries and forgets another conversation's messages.
    func show(_ thread: MessageThread, me: Int?) {
        if threadId != thread.threadId {
            threadId = thread.threadId
            history = [:]
            readNumbers = [:]
            changedHere = []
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

    func loadLatest(
        using model: AppModel, threadId id: Int, animation: Animation? = nil,
        willAnimateNewest: () -> Void = {}
    ) async {
        guard !Task.isCancelled else { return }
        state.phase = .loading
        switch await fetchPage(using: model, threadId: id, before: nil) {
        case .success(let list):
            for message in list.messages { history[message.id] = message }
            hasMore = list.hasMore
            state = CollectionState(phase: .idle, lastSuccess: Date())
            if let animation {
                let updated = MessagePlacement.transcript(embedded: embedded, history: history, me: me)
                let newest = updated.last
                let receivedOwnMessage = newest?.isMine == true && newest?.id != placements.last?.id
                if receivedOwnMessage { willAnimateNewest() }
                NewHomeInput.animate(receivedOwnMessage ? animation : nil) { placements = updated }
            } else {
                rebuild()
            }
        case .failure(let error):
            state.phase = .failed(model.message(for: error))
        case nil:
            if threadId == id, state.phase == .loading { state.phase = .idle }
        }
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
        guard !Task.isCancelled, hasMore, !isLoadingOlder, let cursor = placements.first?.id else { return }
        isLoadingOlder = true
        olderError = nil
        defer { if threadId == id { isLoadingOlder = false } }
        switch await fetchPage(using: model, threadId: id, before: cursor) {
        case .success(let list):
            let page = list.messages.filter { $0.id < cursor }
            for message in page { history[message.id] = message }
            hasMore = list.hasMore && !page.isEmpty
            rebuild()
        case .failure(let error):
            olderError = model.message(for: error)
        case nil:
            break
        }
    }

    /// Reads one page and drops the result if the task was cancelled or another conversation opened.
    private func fetchPage(using model: AppModel, threadId id: Int, before: Int64?) async -> Result<MessageList, any Error>? {
        let size = Self.pageSize
        let read = pageReads
        pageReads += 1
        do {
            // A read already under way may have begun before the person sent, starred or deleted something, so none
            // is ever joined.
            var list = try await model.fetch(key: "messages-\(id)-\(UUID())") {
                try await $0.messages(threadId: id, before: before, pageSize: size)
            }
            guard !Task.isCancelled, threadId == id else { return nil }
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

    private func rebuild() {
        placements = MessagePlacement.transcript(embedded: embedded, history: history, me: me)
    }
}
