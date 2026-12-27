import AppKit
import LaerCore
import SwiftUI

/// What a file row opens and how it is cited.
struct NewCourseFile: Equatable {
    var resource: Resource
    /// Set for a plan's element, which opens through the plan route.
    var element: PlanPreview.Element?
    /// A plain web address (a plan's note that is only a link).
    var web: URL?

    var isHomework: Bool { element?.isHomework == true }

    @MainActor func open(courseId: Int, plan: PlanPreview?, navigation: Navigation, openURL: OpenURLAction) {
        if let web {
            openURL(web)
        } else if let element {
            _ = navigation.openPlanElement(element, courseId: courseId, plan: plan)
        } else {
            var resource = resource
            resource.courseId = courseId
            navigation.openFilesRow(resource, courseId: courseId)
        }
    }
}

/// What the Hide item in a Resources row's menu does. Nil for rows that cannot be hidden.
struct NewCourseHideAction {
    /// The person hid it and it is shown only because hidden items are shown again.
    var isHidden: Bool
    var toggle: () -> Void

    var menuItem: some View {
        Button(action: toggle) {
            Label(isHidden ? "Show Again" : "Hide", systemImage: isHidden ? Symbol.unhide : Symbol.hide)
        }
    }
}

/// Files, links and plain readings share the same layout. Only actionable rows wrap it in a button.
struct NewCourseMaterialLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let symbol: String
    let tint: Color
    /// Nil shows the whole title: a teacher's citation, whose page range is at its end.
    let titleLines: Int?
    var leading: CGFloat = Space.rowInset
    var markers: [(symbol: String, label: String)] = []
    var downloading = false
    var isPast = false

    private static let iconWidth: CGFloat = 18
    /// What a row takes from its name's width: the icon and the row's own insets.
    static let aroundName = Space.rowInset + iconWidth + Space.s8 + Space.rowInset

    var body: some View {
        HStack(alignment: .top, spacing: Space.s8) {
            Image(systemName: symbol)
                .font(.system(size: GlyphSize.row))
                .foregroundStyle(tint)
                .frame(width: Self.iconWidth, height: 20)
                .accessibilityHidden(true)
            name
            if downloading {
                ProgressView().controlSize(.mini).accessibilityLabel("Downloading")
            }
        }
        .frame(maxWidth: .infinity, minHeight: Size.listRowCompact - Space.s8, alignment: .leading)
        .padding(.leading, leading)
        .padding(.trailing, Space.rowInset)
        .padding(.vertical, Space.s4)
    }

    private var name: some View {
        let tokens = NewUITokens(scheme: scheme)
        // Past plans keep their files in full ink: they are still the readings students come for.
        let ink = tokens.text
        let glyphInk = isPast ? tokens.coursePastMuted : tokens.muted
        return markers.reduce(Text(title)) { text, marker in
            let glyph = Text(Image(systemName: marker.symbol)).font(.system(size: GlyphSize.micro)).foregroundColor(glyphInk)
            // No break before the mark: it wraps with the last word, never alone.
            return Text("\(text)\u{00A0}\u{00A0}\(glyph)")
        }
        .font(NewUITokens.font(.body))
        .foregroundStyle(ink)
        .lineLimit(titleLines)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(([title] + markers.map(\.label)).joined(separator: ", "))
    }
}

/// A file in a plan or in Resources: kind icon, name without extension and markers right after the name.
/// Clicking opens the file in the reader beside the content; the context menu holds the rest.
struct NewCourseFileRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme

    /// Written on hover and read only by the save control, so hovering neither redraws the row nor looks for
    /// its file on disk again.
    @StateObject private var hover = NewHoverHolder()

    let file: NewCourseFile
    let courseId: Int
    var plan: PlanPreview?
    var isPast = false
    /// A very narrow Plans pane beside the reader needs extra lines for filenames.
    var titleLines: Int? = 2
    /// Resources rows sit one icon column in per level, in the row's own leading padding.
    var leading: CGFloat = Space.rowInset
    /// Set on top-level Resources rows, which the person may hide.
    var hide: NewCourseHideAction?
    /// The row's place in a list the arrow keys move through.
    var keys: (cursor: NewCourseListCursor, id: String)?

    /// Builds the save control only once the row is hovered. Off where the keyboard or VoiceOver must find it from the start.
    var deferControls = false

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var resource: Resource {
        var resource = file.resource
        resource.courseId = courseId
        return resource
    }
    private var classification: FileOpen.Classification { FileOpen.Classification(resource) }
    private var canFetchFile: Bool {
        file.web == nil && classification.opensAsFile && file.element?.isResource != false
            && model.downloadStates[resource.id] != .websiteOnly
    }

    private var localFile: URL? {
        file.web == nil ? model.localFileURL(for: resource.id) : nil
    }

    /// The name without its extension, when the extension says what kind of file it is.
    static func title(of file: NewCourseFile, _ resource: Resource, isSaved: Bool) -> String {
        if file.web != nil { return resource.title }
        let hasKnownExtension = FileOpen.Classification(resource).showsFileActions || isSaved
        return hasKnownExtension ? NewMaterialFileRow.displayName(resource.title) : resource.title
    }

    /// The row's icon, name and markers: the same for a row that is only measured, so both come out the same height.
    private static func label(
        for file: NewCourseFile, _ resource: Resource, isSaved: Bool, isPast: Bool, titleLines: Int?, leading: CGFloat = Space.rowInset,
        model: AppModel, scheme: ColorScheme
    ) -> NewCourseMaterialLabel {
        // As in Home: anything that is neither a folder nor a file of a known type is a link.
        let isLink = file.web != nil || (!resource.isFolder && !FileOpen.Classification(resource).showsFileActions && !isSaved)
        var markers: [(symbol: String, label: String)] = []
        if file.isHomework { markers.append((Symbol.homework, String(localized: "Homework"))) }
        if isSaved { markers.append((Symbol.saved, String(localized: "Saved"))) }
        return NewCourseMaterialLabel(
            title: title(of: file, resource, isSaved: isSaved),
            symbol: Symbol.file(fileName: resource.title, isFolder: resource.isFolder, isLink: isLink),
            tint: NewUITokens(scheme: scheme).fileKindColor(fileName: resource.title, isFolder: resource.isFolder, isLink: isLink, past: isPast),
            titleLines: titleLines, leading: leading, markers: markers,
            downloading: model.downloadStates[resource.id] == .downloading && model.fileSaves[resource.id] == nil,
            isPast: isPast
        )
    }

    /// What in a file's state takes room from its name, and so can wrap it. Read without looking at the disk.
    struct Room: Equatable {
        var isSaved: Bool
        var isSaving: Bool
        var isDownloading: Bool
        var isWebsiteOnly: Bool

        @MainActor init(_ id: String, model: AppModel) {
            let download = model.downloadStates[id]
            isSaved = model.savedAssets[id] != nil
            isSaving = model.fileSaves[id] != nil
            isDownloading = download == .downloading
            isWebsiteOnly = download == .websiteOnly
        }
    }

    /// Non-interactive copy with the exact same wrapping and height, used when measuring offscreen plans
    /// so SwiftUI never builds buttons, focus responders, menus or accessibility nodes for distant rows.
    struct Measure: View {
        @Environment(AppModel.self) private var model
        @Environment(\.colorScheme) private var scheme

        let file: NewCourseFile
        let courseId: Int
        var isPast = false
        var titleLines: Int? = 2

        private var resource: Resource {
            var resource = file.resource
            resource.courseId = courseId
            return resource
        }

        var body: some View {
            let resource = resource
            let saved = file.web == nil && model.localFileURL(for: resource.id) != nil
            let showsSaveSlot = file.web == nil && file.element?.isResource != false
                && NewFileSaveActions.isOffered(for: resource, isSaved: saved, model: model)
            HStack(spacing: 0) {
                NewCourseFileRow.label(
                    for: file, resource, isSaved: saved, isPast: isPast, titleLines: titleLines, model: model, scheme: scheme
                )
                if showsSaveSlot {
                    Color.clear.frame(width: NewFileSaveActions.width, height: 1)
                }
            }
        }
    }

    var body: some View {
        let _ = NewCourseRenders.note(.file, item: "\(resource.id) \(file.element?.id ?? 0) \(file.web?.absoluteString ?? "")")
        // The row keeps its own keyboard focus: a list-wide focus value read by every row would redraw all of
        // them whenever focus moves. It also looks for its saved file on disk once per drawing.
        let local = localFile
        HStack(spacing: 0) {
            openButton(local: local)
            if file.web == nil, file.element?.isResource != false {
                NewFileSaveActionsOnHover(resource: resource, hover: hover.flag, isSaved: local != nil,
                                          deferControls: deferControls)
            }
        }
        .onHover { over in
            hover.flag.isOn = over
            // Rows sliding under a still pointer while the person scrolls do not start looking up their links.
            if file.web == nil, !(over && NewCourseScrolling.isLive) { model.links.pointer(resource, isOver: over) }
        }
    }

    private func openButton(local: URL?) -> some View {
        NewCourseFileOpenButton(resourceID: file.web == nil ? resource.id : nil, keys: keys, action: { openURL in
            if let keys {
                keys.cursor.move(to: keys.id, reveals: false)
                keys.cursor.opened = keys.id
                // Return on a web link closes no file, so what it asked for would wait for this one.
                keys.cursor.returnsFocus = false
            }
            file.open(courseId: courseId, plan: plan, navigation: navigation, openURL: openURL)
        }) {
            Self.label(
                for: file, resource, isSaved: local != nil, isPast: isPast, titleLines: titleLines, leading: leading,
                model: model, scheme: scheme
            )
        }
        .help(resource.title)
        .contextMenu { FileMenuContent { actions(local: local) } }
        .accessibilityIdentifier("course.file.\(resource.id)")
    }

    // MARK: Menu

    private struct FileMenuContent<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { content() }
    }

    @ViewBuilder private func actions(local: URL?) -> some View {
        let ext = local?.pathExtension ?? (canFetchFile ? (resource.title as NSString).pathExtension : "")
        NewCourseFileURLButton(action: openExternally(using:)) {
            NewCourseFileOpenLabel(pathExtension: ext, localFile: local)
        }
        .disabled(local == nil && !canFetchFile && file.web == nil && model.absoluteURL(resource.url) == nil)
        Divider()
        Button { copy(Self.title(of: file, resource, isSaved: local != nil)) } label: { Label("Copy Title", systemImage: Symbol.copy) }
        if let local {
            Divider()
            Button { NSWorkspace.shared.activateFileViewerSelecting([local]) } label: {
                Label("Show in Finder", systemImage: Symbol.showInFinder)
            }
        }
        if file.web == nil, file.element?.isResource != false {
            NewFileSaveActions.MenuItems(resource: resource, isSaved: local != nil)
        }
        if let hide {
            Divider()
            hide.menuItem
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private func openExternally(using openURL: OpenURLAction) {
        if let web = file.web {
            openURL(web)
            return
        }
        let session = CollectionSession(model)
        Task {
            if localFile == nil, canFetchFile { await model.download(resource) }
            guard session.isCurrent(model) else { return }
            if let local = localFile {
                guard DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: local.pathExtension) else {
                    NSWorkspace.shared.activateFileViewerSelecting([local])
                    return
                }
                if let named = ViewerFiles.namedCopy(of: local, title: resource.title) { NSWorkspace.shared.open(named) }
            } else if !canFetchFile, let url = model.absoluteURL(resource.url) {
                openURL(url)
            }
        }
    }
}

/// A file row's button. It alone reads which file the reader shows, so opening a file redraws the buttons of
/// the rows it selects and deselects, not every row.
private struct NewCourseFileOpenButton<Label: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let resourceID: String?
    let keys: (cursor: NewCourseListCursor, id: String)?
    let action: (OpenURLAction) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        let isOn = keys.map { $0.cursor.mark(for: $0.id).isOn } ?? false
        NewHomeButton(
            selected: resourceID != nil && model.viewerItem?.id == resourceID, keyboardFocused: isOn, radius: Radius.m,
            action: { action(openURL) }
        ) {
            label
        }
        .background { if isOn, let keys { NewCourseRowReveal(cursor: keys.cursor, id: keys.id) } }
    }
}

/// A menu button whose action may open a web address. It reads the environment's way of opening one, which
/// changes whenever views above redraw, so the row does not have to.
private struct NewCourseFileURLButton<Label: View>: View {
    @Environment(\.openURL) private var openURL
    let action: (OpenURLAction) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button { action(openURL) } label: { label }
    }
}

/// A row's save control, shown on hover. It alone reads the row's hover.
private struct NewFileSaveActionsOnHover: View {
    let resource: Resource
    @Environment(AppModel.self) private var model
    @State private var reached = false
    let hover: NewHoverFlag
    let isSaved: Bool
    let deferControls: Bool

    private var hasFailure: Bool {
        if case .failed = model.downloadStates[resource.id] { return true }
        return false
    }

    var body: some View {
        if deferControls && !reached && !hover.isOn && model.fileSaves[resource.id] == nil && !hasFailure {
            if NewFileSaveActions.isOffered(for: resource, isSaved: isSaved, model: model) {
                Color.clear.frame(width: NewFileSaveActions.width, height: Size.controlSmall)
            }
        } else {
            // Keep the control once mounted so leaving the row cannot dismiss a confirmation.
            NewFileSaveActions(resource: resource, showsHoverActions: hover.isOn, isSaved: isSaved, drawsOnHover: true)
                .onAppear { reached = true }
        }
    }
}

/// "Open in Preview": asking the system for the default app is slow, so it is done in its own view, which
/// is drawn when the menu opens rather than whenever the row is.
private struct NewCourseFileOpenLabel: View {
    let pathExtension: String
    let localFile: URL?

    var body: some View {
        let _ = NewCourseRenders.note(.openLabel)
        Label(NewHomeLectureFileOpen.menuTitle(pathExtension: pathExtension, localFile: localFile), systemImage: Symbol.open)
    }
}
