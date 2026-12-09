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

    /// Starts a conversation with `people`; the new conversation's id on success.
    func sendNew(text: String, to people: [Int], using model: AppModel) async -> Int? {
        guard canSend(text: text, recipients: people.count, needsRecipient: true) else { return nil }
        let parts = attachments.files.map(\.part)
        var threadId: Int?
        let sent = await action.run {
            threadId = try await model.write {
                try await $0.sendMessage(text: text, toPersonIds: people, attachments: parts).threadId
            }
        }
        guard sent else { return nil }
        attachments.clear()
        return threadId
    }
}

/// An unsent new message: who it is for, the text and the files. Held above the pane so leaving it
/// can ask before the draft is lost.
@MainActor
@Observable
final class NewMessageDraft {
    var recipients: [Recipient] = []
    var text = ""
    let compose = NewMessagesCompose()

    var hasContent: Bool { !text.isBlank || !recipients.isEmpty || !compose.attachments.files.isEmpty }

    func reset() {
        recipients = []
        text = ""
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

    static let pageSize = 30

    /// Shows what the listing already carries and forgets another conversation's messages.
    func show(_ thread: MessageThread, me: Int?) {
        if threadId != thread.threadId {
            threadId = thread.threadId
            history = [:]
            hasMore = false
            state = CollectionState()
            olderError = nil
            isLoadingOlder = false
        }
        self.me = me
        embedded = ([thread.lastMessage].compactMap { $0 }) + (thread.recentMessages?.items ?? [])
        for message in embedded where history[message.id] != nil { history[message.id] = message }
        rebuild()
    }

    func loadLatest(
        using model: AppModel, threadId id: Int, afterSend animation: Animation? = nil,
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
        let key = "messages-\(id)-\(before.map(String.init) ?? "latest")"
        do {
            let list = try await model.fetch(key: key) {
                try await $0.messages(threadId: id, before: before, pageSize: size)
            }
            guard !Task.isCancelled, threadId == id else { return nil }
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
