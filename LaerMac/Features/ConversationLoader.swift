import LaerCore
import SwiftUI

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
                model.meetPeople(in: saved.records)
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
            model.meetPeople(in: page.items)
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

@MainActor
enum ThreadText {
    /// The thread's name, or its other participants; the signed-in person is left out.
    static func title(_ thread: MessageThread, me: Int?) -> String {
        if let name = thread.name, !name.isEmpty { return name }
        let others = (thread.participants ?? []).filter { me == nil || $0.personId != me }
        let names = (others.isEmpty ? thread.participants ?? [] : others).compactMap(\.fullName).filter { !$0.isEmpty }
        if !names.isEmpty { return names.formatted(.list(type: .and)) }
        return "Conversation"
    }
}

/// A message and whose side it is on.
struct MessagePlacement: Identifiable {
    let message: InstantMessage
    /// Sent by the signed-in person. A sender the app cannot identify counts as received.
    let isMine: Bool

    var id: Int64 { message.messageId }

    static func transcript(embedded: [InstantMessage], history: [Int64: InstantMessage], me: Int?) -> [Self] {
        var messages = Dictionary(embedded.map { ($0.id, $0) }, uniquingKeysWith: { _, full in full })
        // The history request can supply a newer signed attachment URL for an embedded message.
        messages.merge(history) { _, fetched in fetched }
        return place(messages.values.sorted { $0.id < $1.id }, me: me)
    }

    static func place(_ messages: [InstantMessage], me: Int?) -> [Self] {
        messages.map { Self(message: $0, isMine: me != nil && $0.createdBy == me) }
    }
}
