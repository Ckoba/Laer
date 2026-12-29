import AppKit
import LaerCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The state of one write the user started. A running write cannot be started again,
/// and a failed one is never retried by itself.
@MainActor
@Observable
final class WriteAction {
    enum Phase: Equatable {
        case idle
        case running
        case failed(String)
    }

    private static let unconfirmed = Phase.failed(ItslearningWriter.failureMessage(for: WriteError.unconfirmed))

    private(set) var phase: Phase = .idle

    /// `mayHaveGone` says that Laer quit during the last attempt, so nobody knows whether it arrived.
    init(mayHaveGone: Bool = false) {
        if mayHaveGone { phase = Self.unconfirmed }
    }

    var isRunning: Bool { phase == .running }
    /// It is on its way, or ended without saying whether it arrived.
    var mayHaveGone: Bool { isRunning || phase == Self.unconfirmed }

    /// Runs `work` once. Returns true on success.
    @discardableResult
    func run(_ work: () async throws -> Void) async -> Bool {
        guard phase != .running else { return false }
        phase = .running
        do {
            try await work()
            phase = .idle
            return true
        } catch {
            phase = .failed(ItslearningWriter.failureMessage(for: error))
            return false
        }
    }

    func clearError() {
        if case .failed = phase { phase = .idle }
    }
}

// MARK: - Files

private enum LocalFileError: Error {
    case unreadable
    case fileTooLarge
    case totalTooLarge

    var message: String {
        switch self {
        case .unreadable: String(localized: "An attachment couldn’t be read or its size couldn’t be verified.")
        case .fileTooLarge: String(localized: "Each attachment must be 50 MiB or smaller.")
        case .totalTooLarge: String(localized: "Attachments must total 100 MiB or less.")
        }
    }
}

/// A file the user picked, read into memory for one upload.
struct PickedFile: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let contentType: String
    let data: Data

    var part: UploadPart { UploadPart(fileName: name, contentType: contentType, data: data) }
}

@MainActor
@Observable
final class AttachmentDraft {
    /// A file attached again is no longer missing, also when it was read after its page was left. Two files from
    /// different folders can share a name, so each one answers for one reminder.
    private(set) var files: [PickedFile] {
        didSet {
            let known = Set(oldValue.map(\.id))
            for file in files where !known.contains(file.id) {
                if let index = missing.firstIndex(of: file.name) { missing.remove(at: index) }
            }
        }
    }
    /// The names of files the draft had when Laer quit, to be attached again.
    private(set) var missing: [String]
    private(set) var error: String?
    /// Files are being read, which starts once they are chosen.
    private(set) var isLoading = false
    @ObservationIgnored private var isChoosing = false

    init(files: [PickedFile] = [], missing: [String] = []) {
        self.files = files
        self.missing = missing
    }

    /// Of all its files, what is kept on this Mac.
    var names: [String] { missing + files.map(\.name) }

    /// Tests give `choose` and `read` of their own: a test cannot answer the open panel.
    func pick(
        animation: Animation? = nil, choose: @MainActor () -> [URL] = AttachmentDraft.chooseInPanel,
        read: @escaping @Sendable ([URL], Int) throws -> [PickedFile] = AttachmentDraft.read
    ) async {
        guard !isLoading, !isChoosing else { return }
        error = nil
        isChoosing = true
        let urls = choose()
        isChoosing = false
        guard !urls.isEmpty, !Task.isCancelled else { return }
        NewHomeInput.animate(animation) { isLoading = true }
        defer { NewHomeInput.animate(animation) { isLoading = false } }

        let existingBytes = files.reduce(0) { $0 + $1.data.count }
        let reading = Task.detached(priority: .userInitiated) { try read(urls, existingBytes) }
        do {
            let picked = try await withTaskCancellationHandler {
                try await reading.value
            } onCancel: {
                reading.cancel()
            }
            try Task.checkCancellation()
            NewHomeInput.animate(animation) { files += picked }
        } catch is CancellationError {
            return
        } catch {
            self.error = (error as? LocalFileError ?? .unreadable).message
        }
    }

    func remove(_ id: UUID) {
        files.removeAll { $0.id == id }
    }

    func clear() {
        files = []
        missing = []
        error = nil
    }

    /// The message they belonged to has arrived. Files attached since stay.
    func forgetMissing() {
        missing = []
    }

    /// The files chosen in the open panel; none when it is cancelled.
    private static func chooseInPanel() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : []
    }

    nonisolated private static func read(_ urls: [URL], existingBytes: Int) throws -> [PickedFile] {
        let perFileLimit = 50 * 1024 * 1024
        let totalLimit = 100 * 1024 * 1024
        var remaining = totalLimit - existingBytes
        return try urls.map { url in
            try Task.checkCancellation()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size >= 0 else {
                throw LocalFileError.unreadable
            }
            guard size <= perFileLimit else { throw LocalFileError.fileTooLarge }
            guard size <= remaining else { throw LocalFileError.totalTooLarge }

            // Bound the actual read as well, in case the file grows after the metadata check.
            let limit = min(perFileLimit, remaining)
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var data = Data()
            data.reserveCapacity(size)
            while data.count <= limit {
                try Task.checkCancellation()
                let count = min(1024 * 1024, limit + 1 - data.count)
                guard let chunk = try file.read(upToCount: count), !chunk.isEmpty else { break }
                data.append(chunk)
            }
            guard data.count <= perFileLimit else { throw LocalFileError.fileTooLarge }
            guard data.count <= remaining else { throw LocalFileError.totalTooLarge }
            remaining -= data.count
            let type = values.contentType?.preferredMIMEType ?? "application/octet-stream"
            return PickedFile(name: url.lastPathComponent, contentType: type, data: data)
        }
    }
}

/// Picked files, each removable before sending, and feedback for the selection in progress.
struct AttachmentList: View {
    let draft: AttachmentDraft

    var body: some View {
        ForEach(draft.files) { file in
            HStack(spacing: Space.s6) {
                Image(systemName: Symbol.material)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.textMuted)
                    .accessibilityHidden(true)
                Text(file.name)
                    .font(Type.t12)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                Text(Int64(file.data.count).formatted(.byteCount(style: .file)))
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                IconButton(Symbol.close, label: "Remove \(file.name)") { draft.remove(file.id) }
                    .disabled(draft.isLoading)
            }
        }
        if draft.isLoading {
            HStack(spacing: Space.s6) {
                Spinner()
                Text("Reading attachments…").font(Type.t11).foregroundStyle(Color.textMuted)
            }
        }
        if let error = draft.error { ErrorLine(error) }
    }
}

// MARK: - Text input

/// A multi-line field on the design's tokens.
struct TextArea: View {
    let label: String
    @Binding var text: String
    let minHeight: CGFloat
    @FocusState private var isFocused: Bool

    /// Lines shown before the field grows, from the requested height.
    private var minLines: Int { max(2, Int((minHeight - 2 * Space.s6) / 17)) }

    var body: some View {
        TextField(label, text: $text, prompt: Text(label).foregroundStyle(Color.textMuted), axis: .vertical)
            .textFieldStyle(.plain)
            .font(Type.body)
            .foregroundStyle(Color.text)
            .lineLimit(minLines...12)
            .focused($isFocused)
            .padding(.horizontal, Space.s8)
            .padding(.vertical, Space.s6)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .fieldChrome(focused: isFocused)
            // The padding around the text belongs to the field too.
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .accessibilityLabel(label)
    }
}

// MARK: - Confirm in place

/// Replaces a destructive control with Confirm and Cancel, sliding in from the leading edge.
struct ConfirmInPlace: View {
    let confirmTitle: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: Space.s8) {
            TextButton(confirmTitle, role: .danger, action: onConfirm)
            TextButton("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .transition(.move(edge: .leading).combined(with: .opacity))
    }
}

// MARK: - New conversation

/// Debounced people search for the To field. Only people who can receive messages are kept.
@MainActor
@Observable
final class RecipientSearch {
    private(set) var results: [Recipient] = []
    private(set) var state = CollectionState()
    private var answered = ""

    func clear() {
        results = []
        answered = ""
    }

    func hasAnswered(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines) == answered }

    /// Who `text` finds. While its own search is on the way, the earlier answer narrowed to the names with words that
    /// start with it, so Return never adds someone the field does not say.
    func matches(_ text: String) -> [Recipient] {
        if hasAnswered(text) { return results }
        let words = NewCourseText.words(text)
        guard !words.isEmpty else { return [] }
        return results.filter { NewCourseText.matches($0.label ?? "", words: words) }
    }

    @discardableResult
    func run(for text: String, using model: AppModel) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            clear()
            state = CollectionState()
            return false
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return false }
        state.phase = .loading
        do {
            let found = try await model.fetch(key: "recipients-\(trimmed)") { try await $0.searchRecipients(trimmed) }
            guard !Task.isCancelled else { return false }
            let people = found.filter { $0.isPerson && $0.canReceive != false }
            // Up to a hundred strangers: only who is written to is saved.
            model.account?.people.meet(people.map(\.label), keeping: false)
            results = people
            answered = trimmed
            state = CollectionState(phase: .idle, lastSuccess: Date())
            return true
        } catch is CancellationError {
            state.phase = .idle
            return false
        } catch {
            state.phase = .failed(model.message(for: error))
            return false
        }
    }
}

// MARK: - Bulletin comments

/// A comment being written under one update. `AccountDrafts` keeps it, so it outlives the page and the window.
@MainActor
@Observable
final class CommentDraft {
    var text = ""
    let post = WriteAction()
}

/// Comments under a bulletin, with the signed-in person's own comments editable.
struct BulletinComments: View {
    @Environment(AppModel.self) private var model
    let bulletin: Bulletin
    @State private var loader: CollectionLoader<BulletinComment>

    init(bulletin: Bulletin) {
        self.bulletin = bulletin
        let id = bulletin.bulletinId
        _loader = State(initialValue: CollectionLoader(.bulletinComments(bulletinId: id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            if loader.records.isEmpty {
                EmptyState(state: loader.state, empty: "No comments")
            } else {
                FreshnessLine(state: loader.state)
            }
            ForEach(loader.records) { comment in
                CommentRow(comment: comment) { await readAgain() }
            }
            if bulletin.allowComments != false, let draft = model.account?.drafts.commentDraft(for: bulletin.bulletinId) {
                TextArea(label: "Comment", text: Bindable(draft).text, minHeight: 40)
                HStack(spacing: Space.s8) {
                    Spacer(minLength: Space.s8)
                    if draft.post.isRunning { Spinner() }
                    if case .failed(let message) = draft.post.phase { ErrorLine(message) }
                    TextButton("Post", role: .primary) { Task { await submit(draft) } }
                        .disabled(draft.post.isRunning || draft.text.isBlank)
                }
            }
        }
        .padding(.leading, Space.s16)
        .task { await loader.load(using: model) }
    }

    private func submit(_ draft: CommentDraft) async {
        let text = draft.text
        let id = bulletin.bulletinId
        if await draft.post.run({ _ = try await model.write { try await $0.postComment(bulletinId: id, text: text) } }) {
            if draft.text == text { draft.text = "" }
            await readAgain()
        }
    }

    /// After a change of the person's own. A read that began before it does not have it, so none is joined.
    private func readAgain() async { await loader.refresh(using: model, since: UUID()) }
}

private struct CommentRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let comment: BulletinComment
    let onChange: () async -> Void
    @State private var editing: String?
    @State private var confirmingDelete = false
    @State private var action = WriteAction()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s8) {
                Avatar(name: comment.author?.fullName, imageURL: comment.author?.imageURLString, size: 28,
                       colors: NewUITokens(scheme: scheme).messageAvatar(for: model.personColor(comment.author?.fullName)))
                Text(comment.author?.fullName ?? "Unknown author")
                    .font(Type.t12.weight(.semibold))
                    .foregroundStyle(Color.text)
                if let date = comment.created {
                    Text(date.formatted(.relative(presentation: .named)))
                        .font(Type.t11)
                        .foregroundStyle(Color.textMuted)
                }
                Spacer(minLength: Space.s8)
                if confirmingDelete {
                    ConfirmInPlace(confirmTitle: "Delete", onConfirm: { Task { await delete() } }, onCancel: {
                        withMotion(Motion.fast, reduceMotion: reduceMotion) { confirmingDelete = false }
                    })
                } else if editing == nil {
                    if comment.allowEdit == true {
                        TextButton("Edit") { editing = comment.text ?? "" }
                    }
                    if comment.allowDelete == true {
                        TextButton("Delete", role: .danger) {
                            withMotion(Motion.fast, reduceMotion: reduceMotion) { confirmingDelete = true }
                        }
                    }
                }
            }
            if let draft = editing {
                TextArea(label: "Comment", text: Binding(get: { draft }, set: { editing = $0 }), minHeight: 40)
                HStack(spacing: Space.s8) {
                    Spacer(minLength: Space.s8)
                    if action.isRunning { Spinner() }
                    TextButton("Cancel") { editing = nil }
                    TextButton("Save", role: .primary) { Task { await save(draft) } }
                        .disabled(action.isRunning || draft.isBlank)
                }
            } else {
                Text(comment.text ?? "")
                    .font(Type.body)
                    .foregroundStyle(Color.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .failed(let message) = action.phase { ErrorLine(message) }
        }
        .padding(.vertical, Space.s4)
    }

    private func save(_ text: String) async {
        let id = comment.commentId
        if await action.run({ try await model.write { try await $0.editComment(commentId: id, text: text) } }) {
            if editing == text { editing = nil }
            await onChange()
        }
    }

    private func delete() async {
        let id = comment.commentId
        if await action.run({ try await model.write { try await $0.deleteComment(commentId: id) } }) {
            await onChange()
        }
        confirmingDelete = false
    }
}

// MARK: - Assignment

/// An unsent answer to one assignment. `AccountDrafts` keeps it, until it is sent or discarded.
@MainActor
@Observable
final class AssignmentDraft {
    /// What is kept on this Mac between launches.
    struct Saved: Codable, Equatable {
        var text: String
        /// The names of its files. The files themselves last only until Laer quits.
        var files: [String]?
    }

    var text: String
    let attachments: AttachmentDraft
    let submit: WriteAction
    /// The answer just sent, until a read of the assignment that began afterwards says which one it holds.
    var submittedAnswer: Int? {
        didSet { if submittedAnswer != nil { sent = UUID() } }
    }
    /// Marks the latest submission, so a read from before it is never taken for one after it.
    private(set) var sent: UUID?

    init(_ saved: Saved? = nil, attachments: AttachmentDraft? = nil, submit: WriteAction = WriteAction()) {
        self.submit = submit
        text = saved?.text ?? ""
        self.attachments = attachments ?? AttachmentDraft(missing: saved?.files ?? [])
    }

    /// There is something to submit.
    var hasInput: Bool { !text.isBlank || !attachments.files.isEmpty }
    /// There is something to keep.
    var hasContent: Bool { hasInput || !attachments.missing.isEmpty }
    /// Attached files last only until Laer quits, and text that couldn't be saved no longer.
    func losesContent(saveFailed: Bool) -> Bool { !attachments.files.isEmpty || (saveFailed && !text.isBlank) }

    var saved: Saved? {
        guard hasContent else { return nil }
        let files = attachments.names
        return Saved(text: text, files: files.isEmpty ? nil : files)
    }

    func clear() {
        text = ""
        attachments.clear()
    }

    /// Submits it once. It is forgotten only when the site has it: after a failure it may have arrived or not, so it
    /// stays. Text typed meanwhile stays too.
    func send(to elementId: Int, using model: AppModel) async -> Bool {
        guard !submit.isRunning, !attachments.isLoading, hasInput, let copy = saved else { return false }
        let drafts = model.account?.drafts
        let parts = attachments.files.map(\.part)
        var answer: Int?
        let sent = await submit.run {
            answer = try await model.submitAssignment(elementId: elementId, text: copy.text, attachments: parts)
        }
        guard sent else { return false }
        submittedAnswer = answer
        let typedMeanwhile = text == copy.text ? "" : text
        clear()
        text = typedMeanwhile
        drafts?.forget(.answer(copy, elementId: elementId, answerId: answer), current: model.account?.drafts)
        return true
    }
}

/// An assignment's description, files, the person's answer, and a submit form.
struct AssignmentView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    let elementId: Int
    let fallbackTitle: String
    let onClose: () -> Void
    @State private var loader: CollectionLoader<Assignment>
    /// The student's own answer, once the assignment names one.
    @State private var answer: (personId: Int, loader: CollectionLoader<AssignmentAnswer>)?
    let draft: AssignmentDraft
    let allowsSubmission: Bool
    /// Where the person asked to go while an answer was unsent, held until they confirm.
    @State private var pendingLeave: Leave?
    @State private var attachmentSaveFailed = false

    private enum Leave {
        case close, course(Int)

        var isClose: Bool {
            if case .close = self { return true }
            return false
        }
    }

    init(
        elementId: Int, title: String, draft: AssignmentDraft, allowsSubmission: Bool = true, onClose: @escaping () -> Void
    ) {
        self.elementId = elementId
        self.fallbackTitle = title
        self.draft = draft
        self.allowsSubmission = allowsSubmission
        self.onClose = onClose
        _loader = State(initialValue: CollectionLoader(.assignment(elementId: elementId)))
    }

    var body: some View {
        let assignment = loader.records.first { $0.elementId == elementId }
        let title = assignment?.title ?? fallbackTitle
        let headerID = "assignment.header.\(elementId)"
        Group {
            NewMaterialReader(title: title, headingID: headerID, website: attachmentURL, onBack: { leave(.close) }) {
                VStack(alignment: .leading, spacing: Space.s8) {
                    courseLine(deadline: assignment?.deadline, isForGroup: assignment?.isForGroup == true)
                    assignmentContent(assignment)
                }
            }
        }
        .task {
            await readAssignment { sent in
                await loader.load(using: model, since: sent) { _ in (allowsSubmission && draft.hasContent) || draft.submittedAnswer != nil }
            }
        }
        .task(id: answerRequest) { await loadAnswer() }
        .refreshAction {
            await readAssignment { await loader.refresh(using: model, since: $0) }
            await refreshAnswer()
        }
        .unsentDraft(asksBeforeLeaving)
        // Kept like a message: after a pause in typing and on leaving.
        .onChange(of: draft.saved) { model.account?.drafts.flushSoon() }
        .onDisappear { model.account?.drafts.flush() }
        .onExitCommand { leave(.close) }
        // The same question Back asks before it drops a draft.
        .alert(
            "Discard your draft?",
            isPresented: Binding(get: { pendingLeave != nil }, set: { if !$0 { pendingLeave = nil } }),
            presenting: pendingLeave
        ) { leave in
            Button(leave.isClose ? "Discard and Go Back" : "Discard and Open", role: .destructive) {
                model.account?.drafts.discardAssignmentDraft(for: elementId)
                perform(leave)
            }
            Button("Keep Editing", role: .cancel) {}
        } message: { _ in
            if isSubmitting {
                Text("This discards the local draft. The submission in progress may still finish.")
            } else {
                Text("This discards the local draft.")
            }
        }
    }

    @ViewBuilder private func assignmentContent(_ assignment: Assignment?) -> some View {
        FreshnessLine(state: loader.state)
        if let assignment {
            if let html = assignment.text, !html.isEmpty {
                RichTextView(html: html, tone: .reader)
                    .frame(maxWidth: Size.readingMax, alignment: .leading)
                    .padding(.vertical, Space.s8)
            }
            ForEach(assignment.files ?? []) { fileRow($0) }
            answerSection(for: assignment)
        } else {
            if case APIError.forbidden? = loader.lastError {
                EmptyLine("This task has no assignment details")
            } else {
                EmptyState(state: loader.state, empty: "This assignment is unavailable")
            }
            if allowsSubmission { recoverableDraft }
        }
    }

    /// A file of the assignment or of the answer. It opens the assignment's page on the website, which has both: no route
    /// for an answer's files has been seen yet.
    @ViewBuilder private func fileRow(_ file: AssignmentFile) -> some View {
        let address = attachmentURL
        let action = { openAttachment(file, at: address) }
        NewMaterialFileRow(name: file.name ?? "File", websiteOnly: address != nil, action: action)
            .disabled(address == nil)
    }

    /// Leaves at once, or asks first when an answer is unsent.
    /// The text is kept on this Mac, so leaving asks only when something would be lost, as a reply does.
    private var asksBeforeLeaving: Bool {
        allowsSubmission && draft.losesContent(saveFailed: model.account?.drafts.answersSaveFailed == true)
    }

    private func leave(_ leave: Leave) {
        if asksBeforeLeaving { pendingLeave = leave } else { perform(leave) }
    }

    private func perform(_ leave: Leave) {
        pendingLeave = nil
        switch leave {
        case .close: onClose()
        case .course(let id): navigation.show(.course(id))
        }
    }

    private func openAttachment(_ file: AssignmentFile, at address: URL?) {
        guard let address else { return }
        NSWorkspace.shared.open(address)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "LaerProbeAssignmentAttachment"), let session = model.webSession {
            Task {
                await RouteProbe(session: session).runAssignmentAttachment(file, elementId: elementId, page: address)
            }
        }
        #endif
    }

    private var attachmentURL: URL? {
        let task = task
        return model.absoluteURL(task?.url) ?? model.absoluteURL(task?.contentUrl)
    }

    private var task: StudyTask? { model.account?.tasks.all.first { $0.elementId == elementId } }

    /// The course's dot and name, then when it is due and how far the task is, as list rows say it, and whether a group
    /// hands it in.
    @ViewBuilder private func courseLine(deadline: Date?, isForGroup: Bool) -> some View {
        let task = task
        let status = task?.isFinished == true ? StudyDates.statusText(task?.status) : nil
        let courseId = task?.courseId
        let course = courseId.flatMap { id in model.account?.courses.all.first { $0.courseId == id } }
        let name = course?.shortTitle ?? task?.courseTitle
        let due = StudyDates.usable(deadline ?? task?.deadline)
        if name != nil || due != nil || status != nil || isForGroup {
            HStack(spacing: Space.s6) {
                if let courseId {
                    Circle()
                        .fill(Color.course(courseId))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                if let name, let course, model.selection != .course(course.courseId) {
                    Button { leave(.course(course.courseId)) } label: { Text(name).lineLimit(1) }
                        .buttonStyle(QuietButtonStyle(outset: Space.s4))
                        .focusEffectDisabled()
                        .help("Open course")
                } else if let name {
                    Text(name).lineLimit(1)
                }
                if name != nil, due != nil {
                    Text("·").accessibilityHidden(true)
                }
                if let due {
                    Text("Due \(StudyDates.relative(due))")
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
                if let status {
                    if name != nil || due != nil { Text("·").accessibilityHidden(true) }
                    Text(status).lineLimit(1).fixedSize()
                }
                if isForGroup {
                    if name != nil || due != nil || status != nil { Text("·").accessibilityHidden(true) }
                    Text("Group assignment").lineLimit(1).fixedSize()
                }
            }
            .font(Type.t12)
            .foregroundStyle(Color.textMuted)
        }
    }

    // MARK: Your answer

    private struct AnswerRequest: Equatable {
        let answerId: Int
        let personId: Int
    }

    /// The answer to read: the one just sent, or the one the assignment names. Nil when there is none to ask for.
    private var answerRequest: AnswerRequest? {
        let named = loader.records.first { $0.elementId == elementId }?.answerId
        guard let id = draft.submittedAnswer ?? named, id > 0, case .ready(let person) = model.authState else { return nil }
        return AnswerRequest(answerId: id, personId: person.personId)
    }

    /// Runs `read`. If it began after the latest submission and succeeded, the answer it names, or none, is the current one.
    private func readAssignment(_ read: (UUID?) async -> Void) async {
        let sent = draft.sent
        await read(sent)
        if sent == draft.sent, loader.hasReadAll { draft.submittedAnswer = nil }
    }

    private func loadAnswer() async {
        guard let request = answerRequest else {
            answer = nil
            return
        }
        if answer?.personId != request.personId {
            answer = (request.personId, CollectionLoader(.assignmentAnswer(elementId: elementId, personId: request.personId)))
        }
        await answer?.loader.load(using: model, since: draft.sent) { $0.first?.answerId != request.answerId || $0.first?.needsFreshText == true }
    }

    /// The answer handed in and the form for a new one. The course's own task page has no form, but shows the answer.
    @ViewBuilder private func answerSection(for assignment: Assignment) -> some View {
        let closed = ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment)
        // The course line says the task is done, so why it takes no more answers is left out.
        let reason = task?.isFinished == true ? nil : closed
        let hasAnswer = draft.submittedAnswer != nil || answerRequest != nil
        if hasAnswer || (allowsSubmission && (closed == nil || reason != nil)) {
            VStack(alignment: .leading, spacing: Space.s8) {
                Text("Your answer")
                    .font(NewUITokens.font(.subheading, .semibold))
                    .foregroundStyle(NewUITokens(scheme: scheme).text)
                    .padding(.top, Space.s8)
                    .accessibilityAddTraits(.isHeader)
                if hasAnswer { ownAnswer(canSubmit: allowsSubmission && closed == nil) }
                if allowsSubmission {
                    if closed == nil {
                        submitForm
                    } else {
                        if let reason { EmptyLine(reason) }
                        recoverableDraft
                    }
                }
            }
        } else if allowsSubmission {
            recoverableDraft
        }
    }

    @ViewBuilder private func ownAnswer(canSubmit: Bool) -> some View {
        let again = canSubmit ? " Submitting again adds a new one." : ""
        // The route gives the person's answer, not one by its ID, so a saved copy or a late reply can be the one before.
        let shown = answerRequest.flatMap { request in answer?.loader.records.first { $0.answerId == request.answerId } }
        if let shown, let state = answer?.loader.state {
            answerNote(Self.standing(of: shown) + (canSubmit ? "." + again : ""))
            FreshnessLine(state: state)
            if let html = shown.text, !html.isEmpty {
                RichTextView(html: html, tone: .reader)
                    .frame(maxWidth: Size.readingMax, alignment: .leading)
            }
            ForEach(Array((shown.files ?? []).enumerated()), id: \.offset) { _, file in fileRow(file) }
        } else {
            answerNote((draft.submittedAnswer != nil ? "Submitted" : "An answer is on file." + again))
            if case APIError.notFound? = answer?.loader.lastError {
                EmptyLine("itslearning couldn’t find it when Laer asked.", wraps: true)
            } else if case .failed(let message)? = answer?.loader.state.phase {
                HStack(spacing: Space.s8) {
                    ErrorLine(message)
                    NewUIEmptyAction(title: "Retry", small: true, action: { Task { await refreshAnswer() } }).fixedSize()
                }
            } else if answer?.loader.state.phase == .loading {
                Spinner()
            }
        }
    }

    private func refreshAnswer() async {
        guard answerRequest != nil else { return }
        await answer?.loader.refresh(using: model, since: draft.sent)
    }

    private func answerNote(_ text: String) -> some View {
        Text(text)
            .font(NewUITokens.font(.secondary))
            .foregroundStyle(NewUITokens(scheme: scheme).cardMuted)
    }

    /// Handed in only where itslearning gives the time and does not call it a draft.
    private static func standing(of answer: AssignmentAnswer) -> String {
        if answer.isDraft == true { return "Draft" }
        guard let date = StudyDates.usable(answer.submitted) else { return "On file" }
        return "Handed in \(StudyDates.relative(date))"
    }

    @ViewBuilder private var submitForm: some View {
        @Bindable var draft = draft
        let submit = draft.submit
        let attachments = draft.attachments
        TextArea(label: "Answer text", text: $draft.text, minHeight: 120)
        AttachmentList(draft: attachments)
            .disabled(isSubmitting)
        if !draft.attachments.missing.isEmpty {
            answerNote(String(localized: "Attach again before sending: \(draft.attachments.missing.formatted(.list(type: .and)))"))
        }
        if model.account?.drafts.answersSaveFailed == true {
            ErrorLine(String(localized: "The draft couldn’t be saved on this Mac."))
        }
        HStack(spacing: Space.s8) {
            IconButton(Symbol.attach, label: "Attach files") { Task { await attachments.pick() } }
                .disabled(attachments.isLoading || isSubmitting)
            // The paperclip itself, not its hover square, starts on the answer box's edge.
            .padding(.leading, -Space.s6)
            Text(summary)
                .font(Type.t11)
                .foregroundStyle(Color.textMuted)
            Spacer(minLength: Space.s8)
            if isSubmitting { Spinner() }
            if case .failed(let message) = submit.phase { ErrorLine(message) }
            TextButton("Submit", role: .primary) { Task { await send() } }
                .disabled(isSubmitting || attachments.isLoading || !draft.hasInput)
        }
    }

    private var isSubmitting: Bool { draft.submit.isRunning }

    @ViewBuilder private var recoverableDraft: some View {
        if draft.hasContent {
            let tokens = NewUITokens(scheme: scheme)
            VStack(alignment: .leading, spacing: Space.s8) {
                Text("Your draft")
                    .font(NewUITokens.font(.subheading, .semibold))
                    .foregroundStyle(tokens.text)
                    .accessibilityAddTraits(.isHeader)
                if !draft.text.isEmpty {
                    Text(draft.text)
                        .font(NewUITokens.font(.content))
                        .foregroundStyle(tokens.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(draft.attachments.files) { file in
                    HStack(spacing: Space.s8) {
                        Image(systemName: Symbol.file(fileName: file.name))
                            .foregroundStyle(tokens.fileKindColor(fileName: file.name))
                            .frame(width: Size.icon)
                            .accessibilityHidden(true)
                        Text(NewMaterialFileRow.displayName(file.name))
                            .foregroundStyle(tokens.text)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(file.name)
                        NewUIEmptyAction(title: "Save Copy…", small: true) { saveDraftAttachment(file) }
                            .fixedSize()
                            .accessibilityLabel("Save a copy of \(file.name)")
                    }
                    .font(NewUITokens.font(.content))
                }
                if !draft.attachments.missing.isEmpty {
                    answerNote(String(localized: "No longer attached: \(draft.attachments.missing.formatted(.list(type: .and)))"))
                }
                if attachmentSaveFailed { ErrorLine("The draft attachment couldn’t be saved.") }
            }
            .frame(maxWidth: Size.readingMax, alignment: .leading)
        }
    }

    private func saveDraftAttachment(_ file: PickedFile) {
        attachmentSaveFailed = false
        let panel = NSSavePanel()
        panel.nameFieldStringValue = DownloadStore.sanitizedDisplayName(file.name)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try file.data.write(to: destination, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            attachmentSaveFailed = true
        }
    }

    /// What Submit will send, said before it is pressed.
    private var summary: String {
        let hasText = !draft.text.isBlank
        switch (hasText, draft.attachments.files.count) {
        case (false, 0): return ""
        case (true, 0): return "Submits your text"
        case (false, let n): return n == 1 ? "Submits 1 file" : "Submits \(n) files"
        case (true, let n): return n == 1 ? "Submits your text and 1 file" : "Submits your text and \(n) files"
        }
    }

    private func send() async {
        guard await draft.send(to: elementId, using: model) else { return }
        // The new answer may keep the ID of the one before it, so what is shown is read again.
        await refreshAnswer()
    }
}
