import LaerCore
import SwiftUI

/// What the person is doing to one message: its star or delete under way, why that failed, and whether they are being
/// asked to confirm the delete. Kept by the conversation, because a row far off screen is let go with its state.
@MainActor
@Observable
final class NewMessageWork {
    let action = WriteAction()
    /// Only asks. The delete is sent by the question's own Delete button.
    var confirmingDelete = false
}

/// One message: a bubble in a run, with its star and delete buttons on hover or keyboard focus.
struct NewMessageBubble: View {
    private enum Tool: Hashable { case star, delete }

    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.messagesAreNarrow) private var narrow
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.messagesToday) private var today
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var starBounce = 0
    @State private var pointerStar = false
    @State private var pointerQuestion = false
    @State private var hovering = false
    @FocusState private var focusedTool: Tool?
    let entry: NewMessagesTranscript.Entry
    /// Its text, once a page has brought it.
    let blocks: [RichBlock]?
    let threadId: Int
    let imageURL: String?
    let work: NewMessageWork
    /// What the person just did to it, shown at once wherever in the conversation it is.
    let changed: (InstantMessage) -> Void
    let onChange: () async -> Void

    #if DEBUG
    /// Told of each message drawn, so a spec can count them.
    static var worked: ((Int64) -> Void)?
    #endif

    private static func noteDrawn(_ id: Int64) {
        #if DEBUG
        worked?(id)
        #endif
    }

    private var action: WriteAction { work.action }
    private var confirmingDelete: Bool { work.confirmingDelete }
    private var message: InstantMessage { entry.placement.message }
    private var isMine: Bool { entry.placement.isMine }
    private var isDeleted: Bool { message.isDeleted == true }
    private var isStarred: Bool { message.isStarred ?? false }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    /// A group's received runs reserve the 28 pt picture and its 8 pt gap before the bubble.
    private static let avatarColumn: CGFloat = 36
    private static let textInset = Space.s12
    private var ink: Color { isMine && !isDeleted ? tokens.sentInk : tokens.text }
    private var inkMuted: Color { isMine && !isDeleted ? tokens.sentInk.opacity(0.8) : tokens.muted }
    private var tone: RichTextTone { isMine && !isDeleted ? .sentMessage : .updates }
    private var senderName: String { isMine ? String(localized: "You") : (message.createdByName ?? String(localized: "Unknown sender")) }
    private var showsTools: Bool { !isDeleted }

    private var attachment: (name: String, url: URL?)? {
        let url = model.absoluteURL(message.attachmentUrl)
        guard let name = message.attachmentName.flatMap({ $0.isBlank ? nil : $0 }) ?? (url == nil ? nil : String(localized: "Attachment"))
        else { return nil }
        return (name, url)
    }

    private var text: String? { message.text.flatMap { $0.isBlank ? nil : $0 } }
    private var link: (title: String, url: URL)? {
        guard let link = message.link, let url = model.absoluteURL(link) else { return nil }
        return (message.linkTitle.flatMap { $0.isBlank ? nil : $0 } ?? link, url)
    }
    /// A message that is only a file is the file's own bubble.
    private var standaloneFile: Bool { !isDeleted && text == nil && link == nil && attachment != nil }

    var body: some View {
        let _ = Self.noteDrawn(entry.id)
        VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
            if let label = entry.senderLabel {
                Text(label).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                    .padding(.leading, Self.avatarColumn + Self.textInset).padding(.top, 8)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if entry.inGroup, !isMine { avatar }
                if isMine { Spacer(minLength: narrow ? Space.s8 : 56); if narrow { star } else { tools } }
                bubble.overlay(alignment: isMine ? .topLeading : .topTrailing) { if narrow { floatingTools } }
                if !isMine { if narrow { star } else { tools }; Spacer(minLength: narrow ? Space.s8 : 56) }
            }
            if message.isEdited == true, !isDeleted {
                // Under the bubble's text edge: past the avatar column only where a group shows one.
                Text("Edited").font(NewUITokens.font(.micro, .medium)).foregroundStyle(tokens.muted)
                    .padding(.leading, isMine ? 0 : (entry.inGroup ? Self.avatarColumn : 0) + Self.textInset)
                    .padding(.trailing, isMine ? Self.textInset : 0)
            }
            if confirmingDelete {
                // Only the question moves in. Its room comes at once, or the list, which follows its end, stops short of it.
                confirmation.transition(.opacity.combined(with: .scale(0.92))
                    .animation(NewHomeInput.pointerAnimation(Motion.pop, pointer: pointerQuestion, reduceMotion: reduceMotion)))
            }
            if case .failed(let text) = action.phase {
                Text(text).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { if showsTools { contextActions } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spokenLabel)
    }

    /// Received messages in a group keep a picture column on every line, so the bubbles align.
    @ViewBuilder private var avatar: some View {
        if entry.showsAvatar {
            Avatar(name: message.createdByName, imageURL: imageURL, size: 28,
                   colors: tokens.messageAvatar(for: model.personColor(message.createdByName)))
                .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: 28, height: 1)
        }
    }

    // MARK: Bubble

    private var bubble: some View {
        let shape = bubbleShape
        return Group {
            if isDeleted {
                Text("Deleted").font(NewUITokens.font(.content).italic()).foregroundStyle(tokens.muted).padding(.horizontal, 4)
            } else if standaloneFile, let attachment {
                fileRow(attachment, inBubble: false)
                    .padding(.horizontal, Self.textInset).padding(.vertical, 8)
                    .background(isMine ? tokens.sentBubble : tokens.receivedBubble, in: shape)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let text {
                        RichTextView(html: text, ready: blocks, tone: tone, hugsWidth: true)
                            .accessibilityHidden(true)
                    }
                    if let link {
                        Link(destination: link.url) {
                            Label(link.title, systemImage: Symbol.link).font(NewUITokens.font(.content)).underline()
                        }
                        .foregroundStyle(ink)
                        .environment(\.openURL, OpenURLAction { navigation.openSiteLink($0) ? .handled : .systemAction })
                    }
                    if let attachment { fileRow(attachment, inBubble: true) }
                }
                .padding(.horizontal, Self.textInset).padding(.vertical, 8)
                .background(isMine ? tokens.sentBubble : tokens.receivedBubble, in: shape)
            }
        }
        .frame(maxWidth: 520, alignment: isMine ? .trailing : .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let big: CGFloat = 18, small: CGFloat = 6
        let top = entry.position == .middle || entry.position == .last
        let bottom = entry.position == .first || entry.position == .middle
        // The corners that meet a neighbouring bubble sit on the sender's side.
        let leading = !isMine, trailing = isMine
        return UnevenRoundedRectangle(
            topLeadingRadius: leading && top ? small : big, bottomLeadingRadius: leading && bottom ? small : big,
            bottomTrailingRadius: trailing && bottom ? small : big, topTrailingRadius: trailing && top ? small : big,
            style: .continuous)
    }

    // MARK: Files

    @ViewBuilder private func fileRow(_ file: (name: String, url: URL?), inBubble: Bool) -> some View {
        let state = model.account?.files.states[AccountFiles.messageAttachmentKey(message.messageId)]
        let canOpen = if let url = file.url, let origin = model.site?.baseURL {
            ItslearningHosts.isHostedFile(url, site: origin)
        } else { false }
        let failed = if case .failed = state { true } else { state == .websiteOnly }
        let name = NewMaterialFileRow.displayName(file.name)
        let content = HStack(spacing: Space.s8) {
            Image(systemName: Symbol.file(fileName: file.name))
                .font(.system(size: GlyphSize.row))
                .foregroundStyle(isMine ? tokens.sentInk : tokens.fileKindColor(fileName: file.name))
                .accessibilityHidden(true)
            Text(name).font(NewUITokens.font(.control, .medium)).foregroundStyle(ink).lineLimit(2).truncationMode(.middle)
            if state == .downloading { ProgressView().controlSize(.mini) }
            if !canOpen, file.url != nil {
                Image(systemName: Symbol.website).font(.system(size: GlyphSize.micro, weight: .medium)).foregroundStyle(inkMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, inBubble ? Space.s8 : 0)
        .frame(minHeight: inBubble ? Size.controlFloating : Size.controlSmall, alignment: .leading)
        VStack(alignment: .leading, spacing: Space.s4) {
            if canOpen || file.url != nil {
                // The bubble or the lighter field in it is the button's shape; the press shows inside it.
                NewHomeButton(shaped: true, radius: Radius.m, pressFill: isMine ? tokens.sentInk.opacity(0.14) : nil,
                              chromeInset: inBubble ? 0 : -Space.s4, action: {
                    if canOpen { Task { await model.account?.files.openMessageAttachment(message, threadId: threadId) } }
                    else if let url = file.url { NSWorkspace.shared.open(url) }
                }) {
                    content
                }
                .background {
                    if inBubble {
                        RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                            .fill(isMine ? Color.white.opacity(0.14) : tokens.card)
                    }
                }
                .disabled(state == .downloading)
                .help(canOpen ? String(localized: "Open in Laer") : String(localized: "Open on the website"))
                .accessibilityLabel(canOpen ? Text("\(file.name), open in Laer") : Text("\(file.name), open on the website"))
            } else {
                content
            }
            if failed {
                Text("The attachment couldn’t be opened in Laer.").font(NewUITokens.font(.secondary)).foregroundStyle(inkMuted)
            }
        }
    }

    // MARK: Tools

    @ViewBuilder private var star: some View {
        if isStarred, !isDeleted {
            Image(systemName: Symbol.starFilled).font(.system(size: GlyphSize.micro))
                .foregroundStyle(tokens.courseKindColor(.slides))
                .padding(.bottom, Space.s8).accessibilityHidden(true)
                .transition(.opacity.combined(with: .scale(0.92)))
        }
    }

    /// Star and delete beside the bubble on its inner side. They stay in the accessibility tree and keep
    /// their hit area at rest; they only appear on hover or keyboard focus, but for the star of a starred message.
    @ViewBuilder private var tools: some View {
        if showsTools {
            HStack(spacing: Space.s2) {
                NewHomeButton(radius: Radius.m, action: startStarToggle) {
                    Image(systemName: isStarred ? Symbol.starFilled : Symbol.star)
                        .font(.system(size: GlyphSize.control))
                        .foregroundStyle(isStarred ? tokens.courseKindColor(.slides) : tokens.muted)
                        .contentTransition(pointerStar && !reduceMotion ? .symbolEffect(.replace) : .identity)
                        .symbolEffect(.bounce, value: starBounce)
                        .symbolEffectsRemoved(reduceMotion)
                        .frame(width: Size.controlSmall, height: Size.controlSmall)
                }
                .focused($focusedTool, equals: .star)
                // Beside the bubble the star that says so is the button itself, always there. Floating, the tools come together.
                .opacity(toolsShow || (isStarred && !narrow) ? 1 : 0)
                .help(isStarred ? "Unstar" : "Star")
                .accessibilityLabel(isStarred ? "Unstar" : "Star")
                if message.canDelete != false {
                    NewHomeButton(radius: Radius.m, action: { showConfirmation(true) }) {
                        Image(systemName: Symbol.trash).font(.system(size: GlyphSize.control))
                            .foregroundStyle(tokens.muted).frame(width: Size.controlSmall, height: Size.controlSmall)
                    }
                    .focused($focusedTool, equals: .delete)
                    .opacity(toolsShow ? 1 : 0)
                    .help("Delete…")
                    .accessibilityLabel("Delete…")
                }
            }
            .padding(.bottom, 2)
            .fadesOut(toolsShow)
        }
    }

    /// With no room beside the bubble, they float over its inner corner.
    private var floatingTools: some View {
        tools
            .padding(.top, 2).padding(.horizontal, 2)
            .background {
                if showsTools, toolsShow {
                    FloatingSurface(shape: RoundedRectangle(cornerRadius: Radius.m, style: .continuous)).transition(.opacity)
                }
            }
            .fadesOut(toolsShow)
            .offset(y: -Space.s16)
    }

    private var toolsShow: Bool { hovering || focusedTool != nil || confirmingDelete }

    @ViewBuilder private var contextActions: some View {
        Button(isStarred ? "Unstar" : "Star", action: startStarToggle)
        if message.canDelete != false {
            Divider()
            Button("Delete…", role: .destructive) { showConfirmation(true) }
        }
    }

    private var confirmation: some View {
        HStack(spacing: 6) {
            Text("Delete for everyone?").font(NewUITokens.font(.secondary))
            NewHomeButton(shaped: true, radius: 12, role: .destructive, action: { Task { await delete() } }) {
                Text("Delete").font(NewUITokens.font(.secondary, .semibold))
                    .foregroundStyle(tokens.courseOverdue)
                    .padding(.horizontal, 10).frame(minHeight: 24)
                    .background(tokens.tint, in: Capsule())
            }
            NewHomeButton(shaped: true, radius: 12, action: { showConfirmation(false) }) {
                Text("Cancel").font(NewUITokens.font(.secondary, .medium)).padding(.horizontal, 10).frame(minHeight: 24)
                    .background(tokens.tint, in: Capsule())
            }
            .keyboardShortcut(.cancelAction)
        }
    }

    private var toolAnimation: Animation? {
        NewHomeInput.pointerAnimation(
            Motion.pop, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
    }

    private func showConfirmation(_ show: Bool) {
        pointerQuestion = NewHomeInput.isPointer
        work.confirmingDelete = show
    }

    private func startStarToggle() {
        let pointer = NewHomeInput.isPointer
        let animation = toolAnimation
        Task { await toggleStar(pointer: pointer, animation: animation) }
    }

    private func toggleStar(pointer: Bool, animation: Animation?) async {
        let id = message.messageId
        var result: Bool?
        if await action.run({ result = try await model.write { try await $0.toggleMessageStar(messageId: id) }.isStarred }) {
            var starred = message
            starred.isStarred = result ?? !isStarred
            pointerStar = pointer
            NewHomeInput.animate(animation) {
                changed(starred)
                if pointer && !reduceMotion { starBounce += 1 }
            }
        }
    }

    private func delete() async {
        let id = message.messageId
        let deleted = await action.run { _ = try await model.write { try await $0.deleteMessage(messageId: id) } }
        work.confirmingDelete = false
        guard deleted else { return }
        var gone = message
        gone.isDeleted = true
        changed(gone)
        await onChange()
    }

    private var spokenLabel: String {
        var parts = [senderName]
        if let date = message.created { parts.append(NewMessagesText.stamp(date, now: today ?? .now, calendar: calendar, locale: locale)) }
        let head = parts.joined(separator: ", ")
        var body = isDeleted ? String(localized: "Deleted") : RichTextCache.preview(message.text ?? "")
        if body.isEmpty, let name = message.attachmentName { body = name }
        var label = body.isEmpty ? head : "\(head): \(body)"
        if message.isEdited == true { label += ". " + String(localized: "Edited") }
        if isStarred { label += ". " + String(localized: "Starred") }
        return label
    }
}
