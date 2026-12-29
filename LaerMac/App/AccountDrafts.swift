import Foundation
import LaerCore
import Observation

/// What one account has written and not sent: replies, the new message and answers to assignments. Their
/// text is kept in the account's folder. Attached files last until Laer quits or the account leaves; the draft then names
/// the ones to attach again.
@MainActor
@Observable
final class AccountDrafts {
    /// The conversations with an unsent reply, for the thread list. The text being typed is in its `replyCompose`.
    private(set) var redesignedReplyDrafts: [Int: String]
    private(set) var replyDraftSaveFailed = false
    /// The new message being written, kept wherever the person goes meanwhile, as a reply is. Only sending it or
    /// discarding it empties it.
    let newMessage: NewMessageDraft
    private(set) var newMessageSaveFailed = false
    private(set) var answersSaveFailed = false
    /// Goes up when the site has a message sent from here, for a page that did not send it itself.
    private(set) var messagesSent = 0

    /// Each conversation's reply files and send, kept so a send in flight, its failure and the attached files outlive
    /// the open conversation view.
    @ObservationIgnored private var replyComposes: [Int: NewMessagesCompose] = [:]
    @ObservationIgnored private var assignmentDrafts: [Int: AssignmentDraft]
    @ObservationIgnored private var commentDrafts: [Int: CommentDraft] = [:]
    @ObservationIgnored private var savedAnswers: [Int: AssignmentDraft.Saved]
    /// Files that are there but could not be read. Each is set aside before another is written in its place.
    @ObservationIgnored private var unreadable: Set<URL>
    @ObservationIgnored private var savedNewMessage: NewMessageDraft.Saved?
    @ObservationIgnored private var repliesChanged = false
    /// The names of each reply's files. In a file of their own: version 0.1.14 reads only text from the replies' file.
    @ObservationIgnored private var savedReplyFiles: [Int: [String]]
    /// The messages that may have gone although their draft is still here, such as one being sent when Laer quit. Their
    /// draft then comes back saying so, and is never sent again by itself.
    @ObservationIgnored private var savedSends: Set<String>
    @ObservationIgnored private var save: Task<Void, Never>?
    /// The account has left. The same person may be back already, and the files are then the next object's to write.
    @ObservationIgnored private var isPutAway = false
    /// The latest send of each draft, by its account's folder. The site may answer after the account has left, and until
    /// then a draft read back for the same person is still being sent. Kept only as long as something uses it.
    private static let sends = NSMapTable<NSString, WriteAction>.strongToWeakObjects()
    private let folder: URL
    private let repliesFile: URL
    private let replyFilesFile: URL
    private let newMessageFile: URL
    private let sendsFile: URL
    private let answersFile: URL

    /// How a file is written; a spec swaps it to count writes.
    @ObservationIgnored var writer: (Data, URL) throws -> Void = { data, url in
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    init(folder: URL) {
        self.folder = folder
        repliesFile = folder.appending(path: "message-drafts.json")
        newMessageFile = folder.appending(path: "new-message.json")
        let replies = Self.read([Int: String].self, at: repliesFile)
        redesignedReplyDrafts = replies ?? [:]
        replyFilesFile = folder.appending(path: "reply-files.json")
        let replyFiles = Self.read([Int: [String]].self, at: replyFilesFile)
        savedReplyFiles = replyFiles ?? [:]
        let saved = Self.read(NewMessageDraft.Saved.self, at: newMessageFile)
        savedNewMessage = saved
        sendsFile = folder.appending(path: "unfinished-sends.json")
        let sends = Self.read(Set<String>.self, at: sendsFile) ?? []
        savedSends = sends
        newMessage = NewMessageDraft(
            saved, action: Self.send(of: "new-message", in: folder, mayHaveGone: saved != nil && sends.contains("new-message")))
        let answersFile = folder.appending(path: "assignment-drafts.json")
        let answers = Self.read([Int: AssignmentDraft.Saved].self, at: answersFile)
        self.answersFile = answersFile
        savedAnswers = answers ?? [:]
        assignmentDrafts = [:]
        for (id, saved) in savedAnswers { assignmentDrafts[id] = AssignmentDraft(saved, submit: Self.send(of: "answer-\(id)", in: folder)) }
        let unread = [(repliesFile, replies == nil), (replyFilesFile, replyFiles == nil), (newMessageFile, saved == nil), (answersFile, answers == nil)]
        unreadable = Set(unread.filter { $0.1 && FileManager.default.fileExists(atPath: $0.0.path) }.map(\.0))
    }

    private static func read<Value: Decodable>(_: Value.Type, at file: URL) -> Value? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    /// The send of `draft` that is still under way, or a new one.
    private static func send(of draft: String, in folder: URL, mayHaveGone: Bool = false) -> WriteAction {
        let key = folder.appending(path: draft).path as NSString
        if let send = sends.object(forKey: key), send.isRunning { return send }
        let send = WriteAction(mayHaveGone: mayHaveGone)
        sends.setObject(send, forKey: key)
        return send
    }

    /// A message of this account's is on its way, also one sent before its person signed in again.
    var isSendingMessage: Bool {
        Self.sends.keyEnumerator().contains { key in
            guard let key = key as? NSString, key.deletingLastPathComponent == folder.path,
                  !key.lastPathComponent.hasPrefix("answer-") else { return false }
            return Self.sends.object(forKey: key)?.isRunning == true
        }
    }

    // MARK: Replies

    func replyCompose(for threadId: Int) -> NewMessagesCompose {
        if let compose = replyComposes[threadId] { return compose }
        let name = "reply-\(threadId)"
        let compose = NewMessagesCompose(
            action: Self.send(of: name, in: folder, mayHaveGone: savedSends.contains(name)), missingFiles: savedReplyFiles[threadId] ?? [])
        compose.replyText = redesignedReplyDrafts[threadId] ?? ""
        replyComposes[threadId] = compose
        return compose
    }

    /// Records the live text on the conversation's own compose. The shared drafts dictionary, which the
    /// thread list reads, changes only when a draft appears or disappears; the file is written after a
    /// short idle, when the conversation changes and when the app resigns active.
    func setRedesignedReplyDraft(_ text: String, threadId: Int) {
        let compose = replyCompose(for: threadId)
        let hadDraft = redesignedReplyDrafts[threadId] != nil
        if compose.replyText == text, hadDraft == !text.isEmpty, !replyDraftSaveFailed { return }
        compose.replyText = text
        repliesChanged = true
        if text.isEmpty {
            redesignedReplyDrafts[threadId] = nil
            flush()
            return
        }
        if !hadDraft { redesignedReplyDrafts[threadId] = text }
        flushSoon()
    }

    // MARK: Assignments

    func assignmentDraft(for elementId: Int) -> AssignmentDraft {
        if let draft = assignmentDrafts[elementId] { return draft }
        let draft = AssignmentDraft(submit: Self.send(of: "answer-\(elementId)", in: folder))
        assignmentDrafts[elementId] = draft
        return draft
    }

    func discardAssignmentDraft(for elementId: Int) {
        assignmentDrafts[elementId] = nil
        flush()
    }

    // MARK: Comments

    /// Kept until Laer quits.
    func commentDraft(for bulletinId: Int) -> CommentDraft {
        if let draft = commentDrafts[bulletinId] { return draft }
        let draft = CommentDraft()
        commentDrafts[bulletinId] = draft
        return draft
    }

    /// The updates with a comment begun and not posted.
    var bulletinsWithCommentDrafts: Set<Int> { Set(commentDrafts.filter { !$0.value.text.isBlank }.keys) }

    // MARK: Saving

    /// Writes what changed after a pause in typing.
    func flushSoon() {
        save?.cancel()
        save = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes now what changed since the last write.
    func flush() {
        save?.cancel()
        save = nil
        guard !isPutAway else { return }
        saveNewMessage()
        saveReplies()
        saveSends()
        saveAnswers()
    }

    /// The account leaves the screen. Its text waits in its folder, for when the same person signs in again.
    func putAway() {
        flush()
        isPutAway = true
    }

    private func saveReplies() {
        var files = savedReplyFiles
        for (id, compose) in replyComposes {
            let names = compose.attachments.names
            files[id] = names.isEmpty ? nil : names
        }
        let textChanged = repliesChanged || replyDraftSaveFailed
        guard textChanged || files != savedReplyFiles else { return }
        repliesChanged = false
        var current: [Int: String] = [:]
        for id in redesignedReplyDrafts.keys {
            let text = replyComposes[id]?.replyText ?? redesignedReplyDrafts[id] ?? ""
            if !text.isEmpty { current[id] = text }
        }
        if current != redesignedReplyDrafts { redesignedReplyDrafts = current }
        do {
            if textChanged { try store(current, at: repliesFile) }
            if files != savedReplyFiles {
                try store(files.isEmpty ? nil : files, at: replyFilesFile)
                savedReplyFiles = files
            }
            replyDraftSaveFailed = false
        } catch {
            replyDraftSaveFailed = true
        }
    }

    private func saveSends() {
        var current: Set<String> = []
        if newMessage.saved != nil, newMessage.compose.action.mayHaveGone { current.insert("new-message") }
        for id in Set(redesignedReplyDrafts.keys).union(savedReplyFiles.keys) {
            let name = "reply-\(id)"
            if replyComposes[id]?.action.mayHaveGone ?? savedSends.contains(name) { current.insert(name) }
        }
        guard current != savedSends else { return }
        do {
            try store(current.isEmpty ? nil : current, at: sendsFile)
            savedSends = current
        } catch {
            // The next flush tries again. A draft that could not be saved either already says so.
        }
    }

    private func saveNewMessage() {
        let current = newMessage.saved
        guard current != savedNewMessage else {
            newMessageSaveFailed = false
            return
        }
        do {
            try store(current, at: newMessageFile)
            savedNewMessage = current
            newMessageSaveFailed = false
        } catch {
            newMessageSaveFailed = true
        }
    }

    private func saveAnswers() {
        let current = assignmentDrafts.compactMapValues(\.saved)
        guard current != savedAnswers else {
            answersSaveFailed = false
            return
        }
        do {
            try store(current.isEmpty ? nil : current, at: answersFile)
            savedAnswers = current
            answersSaveFailed = false
        } catch {
            answersSaveFailed = true
        }
    }

    /// Writes `value`, or leaves no file when there is none. A file that could not be read is set aside first.
    private func store<Value: Encodable>(_ value: Value?, at file: URL) throws {
        if unreadable.contains(file) {
            let aside = "\(file.deletingPathExtension().lastPathComponent)-unreadable-\(UUID().uuidString).json"
            try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: aside))
            unreadable.remove(file)
        }
        if let value {
            try writer(JSONEncoder().encode(value), file)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Sent

    enum Sent {
        case reply(String, threadId: Int)
        case newMessage(NewMessageDraft.Saved)
        case answer(AssignmentDraft.Saved, elementId: Int, answerId: Int?)
    }

    /// The site has what was sent from here, so no copy of it is kept as unsent: not the one still showing, not one the
    /// account left when it signed out meanwhile, and not that copy read back since. What was written since stays.
    /// `current` is the drafts of the account signed in now, if any.
    func forget(_ sent: Sent, current: AccountDrafts?) {
        let keeper = if let current, current.folder == folder { current } else { AccountDrafts(folder: folder) }
        switch sent {
        case .reply(let text, let threadId):
            keeper.messagesSent += 1
            let compose = keeper.replyCompose(for: threadId)
            // It is known to have arrived now.
            compose.action.clearError()
            if compose.replyText == text {
                compose.attachments.forgetMissing()
                keeper.setRedesignedReplyDraft("", threadId: threadId)
            }
        case .newMessage(let copy):
            keeper.messagesSent += 1
            if keeper.newMessage.saved == copy { keeper.newMessage.empty() }
        case .answer(let copy, let elementId, let answerId):
            guard let draft = keeper.assignmentDrafts[elementId] else { break }
            if draft.saved == copy { draft.clear() }
            // Its page then reads the answer, as the page it was sent from does.
            if draft.submittedAnswer != answerId { draft.submittedAnswer = answerId }
        }
        keeper.flush()
    }
}
