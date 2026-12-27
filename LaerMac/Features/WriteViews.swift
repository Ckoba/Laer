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

    private(set) var phase: Phase = .idle

    var isRunning: Bool { phase == .running }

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
    private(set) var files: [PickedFile]
    private(set) var error: String?
    private(set) var isLoading = false

    init(files: [PickedFile] = []) {
        self.files = files
    }

    /// Tests give `choose` and `read` of their own: a test cannot answer the open panel.
    func pick(
        animation: Animation? = nil, choose: @MainActor () -> [URL] = AttachmentDraft.chooseInPanel,
        read: @escaping @Sendable ([URL], Int) throws -> [PickedFile] = AttachmentDraft.read
    ) async {
        guard !isLoading else { return }
        error = nil
        NewHomeInput.animate(animation) { isLoading = true }
        defer { NewHomeInput.animate(animation) { isLoading = false } }

        let urls = choose()
        guard !urls.isEmpty, !Task.isCancelled else { return }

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
        error = nil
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
    var minHeight: CGFloat = 56
    @FocusState private var isFocused: Bool

    /// Lines shown before the field grows, from the requested height.
    private var minLines: Int { max(2, Int((minHeight - 2 * Space.s6) / 17)) }

    var body: some View {
        TextField(label, text: $text, axis: .vertical)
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

// MARK: - Message composer

/// The same composer controls for replies and new conversations.
struct MessageComposerBar: View {
    let label: String
    @Binding var text: String
    let canSend: Bool
    let isSending: Bool
    var isReadingAttachments = false
    let onAttach: () -> Void
    let onSend: () -> Void
    @State private var keyboard = MessageKeyboard()
    @FocusState private var focused: Bool

    var body: some View {
        let height = Size.control + Space.s4
        let shape = RoundedRectangle(cornerRadius: Radius.m)
        HStack(alignment: .bottom, spacing: Space.s8) {
            IconButton(Symbol.attach, label: "Attach files", action: onAttach)
                .disabled(isSending || isReadingAttachments)

            TextField(label, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Type.body)
                .foregroundStyle(Color.text)
                .lineLimit(1...6)
                .focused($focused)
                .messageReturnKeys(keyboard, isSending: isSending, canSend: { canSend }, send: startSend)
                .focusEffectDisabled()
                .padding(.horizontal, Space.s12)
                .padding(.vertical, Space.s6)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .background(Color.raised, in: shape)
                .overlay {
                    if focused {
                        shape.strokeBorder(Color.borderStrong, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
                .onTapGesture { focused = true }
                .accessibilityLabel(label)
                .disabled(isSending)

            Button(action: startSend) {
                if isSending {
                    Spinner().accessibilityHidden(true)
                } else {
                    Label("Send", systemImage: Symbol.send).labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accentFill)
            .help("Send (↩)")
            .accessibilityLabel("Send")
            .accessibilityValue(isSending ? "Sending" : "")
            .disabled(!canSend)
        }
        .controlSize(.large)
        .buttonBorderShape(.circle)
    }

    private func startSend() {
        keyboard.willSend()
        onSend()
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
            results = found.filter { $0.isPerson && $0.canReceive != false }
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

/// Starts a conversation with one or more people. Recipients come from the site's search,
/// which returns at most 100 matches, so it runs as the user types.
struct NewMessageView: View {
    @Environment(AppModel.self) private var model
    /// The message the window keeps while other screens show. Without one it lasts as long as this view.
    var kept: NewMessageDraft?
    /// Goes up each time a new message is asked for, also while this one is open.
    var requests = 0
    let onClose: () -> Void
    let onSent: (Int) async -> Void
    @State private var query = ""
    @State private var recipientSearch = RecipientSearch()
    @State private var ownDraft = NewMessageDraft()
    @FocusState private var toFocused: Bool

    private var draft: NewMessageDraft { kept ?? ownDraft }
    private var recipients: [Recipient] { draft.recipients }
    private var attachments: AttachmentDraft { draft.compose.attachments }
    private var action: WriteAction { draft.compose.action }
    private var canSend: Bool {
        draft.compose.canSend(text: draft.text, recipients: recipients.count, needsRecipient: true)
    }

    /// One centred column, at most `readingMax` wide, with equal space left and right.
    private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: Size.readingMax, alignment: .leading)
            .padding(.horizontal, Size.contentInset)
            .frame(maxWidth: .infinity)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            column {
                PageHeader(title: "New message") {
                    IconButton(Symbol.close, label: "Close") {
                        draft.reset()
                        onClose()
                    }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.top, Size.contentInset)
                .padding(.bottom, Space.s12)
            }
            ScrollView {
                column {
                    recipientsField
                        .fieldChrome(focused: toFocused)
                        .disabled(action.isRunning)
                        .padding(.bottom, Space.s12)
                }
            }
            Rectangle().fill(Color.border).frame(height: 1)
            column {
                VStack(alignment: .leading, spacing: Space.s6) {
                    AttachmentList(draft: attachments).disabled(action.isRunning)
                    MessageComposerBar(label: "Message", text: Bindable(draft).text, canSend: canSend, isSending: action.isRunning,
                        isReadingAttachments: attachments.isLoading,
                        onAttach: { Task { await attachments.pick() } }, onSend: { Task { await send() } })
                    if case .failed(let message) = action.phase { ErrorLine(message) }
                }
                .padding(.vertical, Space.s12)
            }
        }
        .background(Color.stage)
        .task(id: query) { await recipientSearch.run(for: query, using: model) }
        // Once the field is in place, inside its scroll view.
        .onAppear { Task { toFocused = true } }
        .onChange(of: requests) { toFocused = true }
        .unsentDraft(kept == nil && (!draft.text.isBlank || !attachments.files.isEmpty))
    }

    /// Chosen people, the field that finds more, and the matches under it.
    private var recipientsField: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            ForEach(recipients) { person in
                HStack(spacing: Space.s6) {
                    Text(person.label ?? "Unknown name")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                    IconButton(Symbol.close, label: "Remove \(person.label ?? "recipient")") {
                        draft.remove(person)
                    }
                }
                .padding(.horizontal, Space.s8)
            }
            TextField("To", text: $query)
                .textFieldStyle(.plain)
                .font(Type.body)
                .foregroundStyle(Color.text)
                .focused($toFocused)
                .padding(.horizontal, Space.s8)
                .frame(height: Size.control)
                .accessibilityLabel("To")
            if recipientSearch.state.phase == .loading { Spinner().padding(.horizontal, Space.s8) }
            if case .failed(let message) = recipientSearch.state.phase { ErrorLine(message).padding(.horizontal, Space.s8) }
            ForEach(recipientSearch.results.filter { r in !recipients.contains { $0.id == r.id } }) { person in
                RowButton(action: {
                    draft.add(person)
                    query = ""
                    recipientSearch.clear()
                }) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(person.label ?? "Unknown name")
                            .font(Type.t13)
                            .foregroundStyle(Color.text)
                            .lineLimit(1)
                        if let detail = [person.role, person.organization].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                            Text(detail)
                                .font(Type.t12)
                                .foregroundStyle(Color.textMuted)
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !query.isEmpty, query.count >= 2, recipientSearch.results.isEmpty,
               recipientSearch.state.phase == .idle, recipientSearch.state.lastSuccess != nil {
                EmptyLine("No one matches").padding(.horizontal, Space.s8)
            }
        }
    }

    private func send() async {
        if let threadId = await draft.send(using: model) { await onSent(threadId) }
    }
}

// MARK: - Bulletin comments

/// Comments under a bulletin, with the signed-in person's own comments editable.
struct BulletinComments: View {
    @Environment(AppModel.self) private var model
    let bulletin: Bulletin
    @State private var loader: CollectionLoader<BulletinComment>
    @State private var draft = ""
    @State private var post = WriteAction()

    init(bulletin: Bulletin) {
        self.bulletin = bulletin
        let id = bulletin.bulletinId
        _loader = State(initialValue: CollectionLoader(.bulletinComments(bulletinId: id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            if loader.records.isEmpty {
                EmptyState(state: loader.state, empty: "No comments")
            }
            ForEach(loader.records) { comment in
                CommentRow(comment: comment) { await loader.refresh(using: model) }
            }
            if bulletin.allowComments != false {
                TextArea(label: "Comment", text: $draft, minHeight: 40)
                HStack(spacing: Space.s8) {
                    Spacer(minLength: Space.s8)
                    if post.isRunning { Spinner() }
                    if case .failed(let message) = post.phase { ErrorLine(message) }
                    TextButton("Post", role: .primary) { Task { await submit() } }
                        .disabled(post.isRunning || draft.isBlank)
                }
            }
        }
        .padding(.leading, Space.s16)
        .task { await loader.load(using: model) }
        .unsentDraft(!draft.isBlank)
    }

    private func submit() async {
        let text = draft
        let id = bulletin.bulletinId
        if await post.run({ _ = try await model.write { try await $0.postComment(bulletinId: id, text: text) } }) {
            if draft == text { draft = "" }
            await loader.refresh(using: model)
        }
    }
}

private struct CommentRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let comment: BulletinComment
    let onChange: () async -> Void
    @State private var editing: String?
    @State private var confirmingDelete = false
    @State private var action = WriteAction()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s8) {
                Avatar(name: comment.author?.fullName, imageURL: comment.author?.imageURLString, size: 28)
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

/// The answer editor's state, kept for the assignment when another screen takes its place.
@MainActor
@Observable
final class AssignmentDraft {
    var text = ""
    let attachments: AttachmentDraft
    let submit = WriteAction()
    /// The answer just sent, until a read of the assignment that began afterwards says which one it holds.
    var submittedAnswer: Int? {
        didSet { if submittedAnswer != nil { sent = UUID() } }
    }
    /// Marks the latest submission, so a read from before it is never taken for one after it.
    private(set) var sent: UUID?

    init(attachments: AttachmentDraft = AttachmentDraft()) {
        self.attachments = attachments
    }

    var hasInput: Bool { !text.isBlank || !attachments.files.isEmpty }
}

/// An assignment's description, files, the person's answer, and a submit form.
struct AssignmentView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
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
            if usesNewUI {
                NewMaterialReader(title: title, headingID: headerID, website: attachmentURL, onBack: { leave(.close) }) {
                    VStack(alignment: .leading, spacing: Space.s8) {
                        courseLine(deadline: assignment?.deadline, isForGroup: assignment?.isForGroup == true)
                        assignmentContent(assignment)
                    }
                }
            } else {
                PageScroll {
                    // Above the title, so the title, course line and body keep one leading edge.
                    IconButton(Symbol.back, label: "Back") { leave(.close) }
                        .padding(.leading, -Space.s6)
                        .padding(.bottom, Space.s4)
                    PageHeader(title: title)
                        .accessibilityIdentifier(headerID)
                    courseLine(deadline: assignment?.deadline, isForGroup: assignment?.isForGroup == true)
                        .padding(.top, -Space.s12)
                        .padding(.bottom, Space.s8)
                    assignmentContent(assignment)
                }
            }
        }
        .task {
            await readAssignment { sent in
                await loader.load(using: model, since: sent) { _ in (allowsSubmission && draft.hasInput) || draft.submittedAnswer != nil }
            }
        }
        .task(id: answerRequest) { await loadAnswer() }
        .refreshAction {
            await readAssignment { await loader.refresh(using: model, since: $0) }
            await refreshAnswer()
        }
        .unsentDraft(allowsSubmission && draft.hasInput)
        .onExitCommand { leave(.close) }
        // The same question Back asks before it drops a draft.
        .alert(
            "Discard your draft?",
            isPresented: Binding(get: { pendingLeave != nil }, set: { if !$0 { pendingLeave = nil } }),
            presenting: pendingLeave
        ) { leave in
            Button(leave.isClose ? "Discard and Go Back" : "Discard and Open", role: .destructive) {
                navigation.discardAssignmentDraft(for: elementId)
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
                RichTextView(html: html, tone: usesNewUI ? .reader : .page)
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
        if usesNewUI {
            NewMaterialFileRow(name: file.name ?? "File", websiteOnly: address != nil, action: action)
                .disabled(address == nil)
        } else {
            RowButton(action: action) {
                HStack(spacing: Space.s8) {
                    Image(systemName: Symbol.file(extension: ((file.name ?? "") as NSString).pathExtension))
                        .font(.system(size: 13, weight: .regular))
                        .frame(width: Size.icon)
                        .foregroundStyle(Color.textMuted)
                        .accessibilityHidden(true)
                    Text(file.name ?? "File")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                    Spacer(minLength: Space.s8)
                    if address != nil { WebsiteMark() }
                }
                .contentShape(Rectangle())
            }
            .disabled(address == nil)
            .padding(.horizontal, -Space.s8)
        }
    }

    /// Leaves at once, or asks first when an answer is unsent.
    private func leave(_ leave: Leave) {
        if allowsSubmission && draft.hasInput { pendingLeave = leave } else { perform(leave) }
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

    private var task: StudyTask? { model.tasks.first { $0.elementId == elementId } }

    /// The course's dot and name, then when it is due and how far the task is, as list rows say it, and whether a group
    /// hands it in.
    @ViewBuilder private func courseLine(deadline: Date?, isForGroup: Bool) -> some View {
        let task = task
        let status = task?.isFinished == true ? StudyDates.statusText(task?.status) : nil
        let courseId = task?.courseId
        let course = courseId.flatMap { id in model.courses.first { $0.courseId == id } }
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
                    .font(usesNewUI ? NewUITokens.font(.subheading, .semibold) : Type.t15)
                    .foregroundStyle(usesNewUI ? NewUITokens(scheme: scheme).text : Color.text)
                    .padding(.top, usesNewUI ? Space.s8 : Space.s24)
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
                RichTextView(html: html, tone: usesNewUI ? .reader : .page)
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
                    if usesNewUI {
                        NewUIEmptyAction(title: "Retry", small: true, action: retryAnswer).fixedSize()
                    } else {
                        TextButton("Retry", action: retryAnswer)
                    }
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

    private func retryAnswer() {
        Task { await refreshAnswer() }
    }

    private func answerNote(_ text: String) -> some View {
        Text(text)
            .font(usesNewUI ? NewUITokens.font(.secondary) : Type.t12)
            .foregroundStyle(usesNewUI ? NewUITokens(scheme: scheme).cardMuted : Color.textMuted)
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

    private var isSubmitting: Bool {
        draft.submit.isRunning || model.submittingAssignments.contains(elementId)
    }

    @ViewBuilder private var recoverableDraft: some View {
        if draft.hasInput {
            let tokens = NewUITokens(scheme: scheme)
            VStack(alignment: .leading, spacing: Space.s8) {
                Text(usesNewUI ? "Your draft" : "Draft")
                    .font(usesNewUI ? NewUITokens.font(.subheading, .semibold) : Type.t13)
                    .foregroundStyle(usesNewUI ? tokens.text : Color.textMuted)
                    .accessibilityAddTraits(.isHeader)
                if !draft.text.isEmpty {
                    Text(draft.text)
                        .font(usesNewUI ? NewUITokens.font(.content) : Type.body)
                        .foregroundStyle(usesNewUI ? tokens.text : Color.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(draft.attachments.files) { file in
                    if usesNewUI {
                        HStack(spacing: Space.s8) {
                            Image(systemName: Symbol.file(fileName: file.name))
                                .symbolRenderingMode(.hierarchical)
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
                    } else {
                        HStack(spacing: Space.s8) {
                            Image(systemName: Symbol.material)
                                .foregroundStyle(Color.textMuted)
                                .accessibilityHidden(true)
                            Text(file.name)
                                .font(Type.t13)
                                .foregroundStyle(Color.text)
                            TextButton("Save Copy…") { saveDraftAttachment(file) }
                                .accessibilityLabel("Save a copy of \(file.name)")
                        }
                    }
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
        let submit = draft.submit
        let attachments = draft.attachments
        guard !isSubmitting, !attachments.isLoading, draft.hasInput else { return }
        let text = draft.text
        let parts = attachments.files.map(\.part)
        var answer: Int?
        let ok = await submit.run {
            answer = try await model.submitAssignment(elementId: elementId, text: text, attachments: parts)
        }
        if ok {
            draft.submittedAnswer = answer
            if draft.text == text { draft.text = "" }
            attachments.clear()
            // The new answer may keep the ID of the one before it, so what is shown is read again.
            await refreshAnswer()
        }
    }
}
