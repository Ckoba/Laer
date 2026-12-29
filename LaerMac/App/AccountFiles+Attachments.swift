import Foundation
import LaerCore

/// Files that hang on a message, a page or an assignment: fetched from their own address and shown in the reader.
extension AccountFiles {
    static let messageAttachmentPrefix = "message-attachment:"

    static func messageAttachmentKey(_ messageId: Int64) -> String {
        messageAttachmentPrefix + String(messageId)
    }

    func messageAttachmentWebsiteURL(_ message: InstantMessage) -> URL? {
        messageWebsites[Self.messageAttachmentKey(message.messageId)] ?? model?.absoluteURL(message.attachmentUrl)
    }

    /// Returns the address to open instead when Laer can't show the attachment, for a notification.
    @discardableResult
    func openMessageAttachment(_ message: InstantMessage, threadId: Int, fromNotification: Bool = false) async -> URL? {
        let messageId = message.messageId
        let key = Self.messageAttachmentKey(messageId)
        guard let model, states[key] != .downloading, case .ready = model.authState, let origin = model.site?.baseURL else { return nil }
        var website = fromNotification ? messageAttachmentWebsiteURL(message) : model.absoluteURL(message.attachmentUrl)
        if let website, !ItslearningHosts.isHostedFile(website, site: origin) {
            return fromNotification ? website : nil
        }
        if fromNotification, states[key] == .websiteOnly, let website { return website }
        guard website != nil || fromNotification else { return nil }

        let opensWebsite = await openAttachment(key: key, name: message.attachmentName, showsPages: fromNotification) {
            await store.asset(for: key)
        } stage: { files in
            try await stageMessageAttachment(at: &website, origin: origin, threadId: threadId, messageId: messageId, files: files)
        } findWebsite: { files in
            // A copy saved from the conversation, opened from a notification that came without an address.
            if website == nil {
                website = try await refreshedMessageAttachmentURL(threadId: threadId, messageId: messageId, files: files)
            }
        }
        guard fromNotification else { return nil }
        if !isClosed, states[key] == .websiteOnly { messageWebsites[key] = website }
        return opensWebsite ? website : nil
    }

    private func stageMessageAttachment(
        at url: inout URL?, origin: URL, threadId: Int, messageId: Int64, files: HostedFiles
    ) async throws -> FileAcquirer.Staged? {
        if let url, let staged = try await files.stage(url) { return staged }
        try files.ensureCurrent()
        if url.map({ !ItslearningHosts.sameOrigin($0, origin) }) != false,
           let fresh = try await refreshedMessageAttachmentURL(threadId: threadId, messageId: messageId, files: files),
           fresh != url {
            url = fresh
            return try await files.stage(fresh)
        }
        return nil
    }

    private func refreshedMessageAttachmentURL(threadId: Int, messageId: Int64, files: HostedFiles) async throws -> URL? {
        guard messageId < Int64.max else { return nil }
        // A listed message may omit the download URL or have an expired one.
        guard let model else { throw CancellationError() }
        let page = try await model.fetch(key: "message-attachment-refresh:\(messageId)") {
            try await $0.messages(threadId: threadId, before: messageId + 1, pageSize: 2)
        }
        try files.ensureCurrent()
        let message = page.messages.first { $0.messageId == messageId && $0.isDeleted != true }
        return model.absoluteURL(message?.attachmentUrl)
    }

    /// The key a file on a page's content block is saved under.
    static func contentFileKey(_ file: ContentFile, blockId: Int) -> String {
        "content-file:\(blockId):\(file.downloadIdentifier)"
    }

    private static func previousContentFileKeys(_ file: ContentFile, blockId: Int) -> [String] {
        file.previousDownloadIdentifiers.map { "content-file:\(blockId):\($0)" }
    }

    private func contentFileURL(_ file: ContentFile) -> URL? {
        guard let origin = model?.site?.baseURL, let url = model?.absoluteURL(file.url),
              ItslearningHosts.isHostedFile(url, site: origin) else { return nil }
        return url
    }

    /// A saved attachment can open offline even when its signed URL is absent.
    func canOpenContentFile(_ file: ContentFile, blockId: Int) -> Bool {
        if contentFileURL(file) != nil { return true }
        if saved[Self.contentFileKey(file, blockId: blockId)] != nil { return true }
        return Self.previousContentFileKeys(file, blockId: blockId).contains { saved[$0] != nil }
    }

    private func savedContentFile(
        _ file: ContentFile, blockId: Int, key: String
    ) async -> LocalAsset? {
        if let saved = await store.asset(for: key) { return saved }
        for previous in Self.previousContentFileKeys(file, blockId: blockId) {
            guard let saved = await store.asset(for: previous) else { continue }
            if let renamed = try? await store.rekey(saved, to: key) {
                if renamed.relativePath == saved.relativePath { self.saved[saved.id] = nil }
                return renamed
            }
            return saved
        }
        return nil
    }

    /// A file on a page, fetched the way a message attachment is and shown in the reader.
    func openContentFile(_ file: ContentFile, blockId: Int) async {
        let key = Self.contentFileKey(file, blockId: blockId)
        _ = await openAttachment(key: key, name: file.name) {
            await savedContentFile(file, blockId: blockId, key: key)
        } stage: { files in
            guard let url = contentFileURL(file) else { return nil }
            return try await files.stage(url)
        }
    }

    static func assignmentAttachmentKey(_ file: AssignmentFile, elementId: Int) -> String {
        "assignment-file:\(elementId):\(file.id)"
    }

    /// Returns the assignment page when its attachment can't be shown in Laer.
    func openHomeAssignmentAttachment(_ file: AssignmentFile, task: StudyTask) async -> URL? {
        let website = model?.absoluteURL(task.url) ?? model?.absoluteURL(task.contentUrl)
        guard let elementId = task.elementId, elementId > 0, file.id > 0 else { return website }
        let key = Self.assignmentAttachmentKey(file, elementId: elementId)
        if states[key] == .websiteOnly, let website { return website }
        let opensWebsite = await openAttachment(key: key, name: file.name, showsPages: true) {
            await store.asset(for: key)
        } stage: { files in
            let url: URL?
            do {
                guard let model else { return nil }
                url = try await model.fetch(key: key) {
                    try await $0.assignmentFileURL(elementId: elementId, fileId: file.id)
                }
            } catch APIError.forbidden {
                return nil
            }
            guard let url else { return nil }
            return try await files.fetch(url)
        }
        return opensWebsite ? website : nil
    }

    /// Shows an attachment from its saved copy, or fetches and saves it first. True when Laer can't show it and the
    /// person still waits for it, so its website opens instead.
    /// - Parameters:
    ///   - showsPages: Only a file the reader can show as pages is saved and opened.
    ///   - findWebsite: Called when a file turns out not to be one the reader can show.
    private func openAttachment(
        key: String, name: String?, showsPages: Bool = false,
        cached: () async -> LocalAsset?,
        stage: (HostedFiles) async throws -> FileAcquirer.Staged?,
        findWebsite: (HostedFiles) async throws -> Void = { _ in }
    ) async -> Bool {
        guard let model, states[key] != .downloading, case .ready = model.authState else { return false }
        let isOfMessage = key.hasPrefix(Self.messageAttachmentPrefix)
        let asked = CollectionSession(model)
        let place = model.selection
        let focusSession = model.reader.keyFocusForOpen
        let choice = model.reader.beginChoice()
        Perf.mark("attachment requested")
        states[key] = .downloading
        defer { if states[key] == .downloading { states[key] = .idle } }
        func check(_ canBeShown: Bool) async throws {
            guard showsPages, !canBeShown else { return }
            if let files = model.hostedFiles() { try await findWebsite(files) }
            throw FileAcquirerError.websiteOnly
        }
        do {
            let asset: LocalAsset
            if let copy = await cached() {
                asset = copy
            } else {
                try Task.checkCancellation()
                guard asked.isCurrent(model) else { return false }
                guard let files = model.hostedFiles(),
                      let staged = try await stage(files) else { throw FileAcquirerError.websiteOnly }
                Perf.mark("attachment acquired")
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard !isClosed else { return false }
                let suggestedName = name.flatMap { $0.isBlank ? nil : $0 } ?? staged.suggestedName
                    ?? (isOfMessage ? String(localized: "Attachment") : String(localized: "File"))
                // Nothing is kept that can't be reached in the app.
                try await check(DownloadStore.canOpenDirectlyInDefaultApp(name: suggestedName, contentType: staged.contentType))
                asset = try await store.commit(
                    stagedFile: staged.file, resourceKey: key,
                    suggestedName: suggestedName,
                    contentType: staged.contentType, at: Date()
                )
                storageRevision += 1
            }
            try Task.checkCancellation()
            guard asked.isCurrent(model), let shown = store.fileURLIfPresent(for: asset) else { return false }
            try await check(DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: shown.pathExtension))
            // A message's attachment is not among the files saved from courses.
            if !isOfMessage { saved[asset.id] = asset }
            // A slow read doesn't pull the reader open after the person has moved on.
            guard model.selection == place, model.reader.choice == choice else { return false }
            model.reader.showOpened(
                ViewerItem(id: key, title: asset.displayName, fileURL: shown, pagesRequest: showsPages ? UUID() : nil),
                focusSession: focusSession
            )
            Perf.mark("attachment shown")
        } catch {
            guard asked.isCurrent(model) else { return false }
            switch error {
            case is CancellationError: break
            case FileAcquirerError.websiteOnly, DownloadError.notADocument:
                states[key] = .websiteOnly
                return model.selection == place && model.reader.choice == choice
            default:
                states[key] = .failed(isOfMessage ? "The attachment couldn’t be opened." : "The file couldn’t be opened.")
            }
        }
        return false
    }
}
