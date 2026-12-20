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

    var body: some View {
        HStack(alignment: .top, spacing: Space.s8) {
            Image(systemName: symbol)
                .font(.system(size: GlyphSize.row))
                .foregroundStyle(tint)
                .frame(width: 18, height: 20)
                .accessibilityHidden(true)
            name
            if downloading {
                ProgressView().controlSize(.mini).accessibilityLabel("Downloading")
            }
        }
        .frame(maxWidth: .infinity, minHeight: Size.listRowCompact - Space.s4, alignment: .leading)
        .padding(.leading, leading)
        .padding(.trailing, Space.rowInset)
        .padding(.vertical, Space.s2)
    }

    private var name: some View {
        let tokens = NewUITokens(scheme: scheme)
        // Past plans keep their files in full ink: they are still the readings students come for.
        let ink = tokens.text
        let glyphInk = isPast ? tokens.coursePastMuted : tokens.muted
        return markers.reduce(Text(title)) { text, marker in
            let glyph = Text(Image(systemName: marker.symbol)).font(.system(size: GlyphSize.micro)).foregroundColor(glyphInk)
            return Text("\(text)  \(glyph)")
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

    private func isLink(local: URL?) -> Bool {
        // As in Home: anything that is neither a folder nor a file of a known type is a link.
        file.web != nil || (!resource.isFolder && !classification.showsFileActions && local == nil)
    }

    /// The name without its extension, when the extension says what kind of file it is.
    private func title(local: URL?) -> String {
        if file.web != nil { return resource.title }
        let base = (resource.title as NSString).deletingPathExtension
        let hasKnownExtension = classification.showsFileActions || local != nil
        return hasKnownExtension ? (base.nonEmpty ?? resource.title) : resource.title
    }

    private func markers(local: URL?) -> [(symbol: String, label: String)] {
        var found: [(String, String)] = []
        if file.isHomework { found.append((Symbol.homework, String(localized: "Homework"))) }
        if local != nil { found.append((Symbol.saved, String(localized: "Saved"))) }
        return found
    }

    var body: some View {
        let _ = NewCourseRenders.note(.file, item: "\(resource.id) \(file.element?.id ?? 0) \(file.web?.absoluteString ?? "")")
        // The row keeps its own keyboard focus: a list-wide focus value read by every row would redraw all of
        // them whenever focus moves. It also looks for its saved file on disk once per drawing.
        let local = localFile
        HStack(spacing: 0) {
            openButton(local: local)
            if file.web == nil, file.element?.isResource != false {
                NewFileSaveActionsOnHover(resource: resource, hover: hover.flag, isSaved: local != nil)
            }
        }
        .onHover { over in
            hover.flag.isOn = over
            // Rows sliding under a still pointer while the person scrolls do not start looking up their links.
            if file.web == nil, !(over && NewCourseScrolling.isLive) { model.pointer(resource, isOver: over) }
        }
    }

    private func openButton(local: URL?) -> some View {
        NewCourseFileOpenButton(resourceID: file.web == nil ? resource.id : nil, keys: keys, action: { openURL in
            if let keys { keys.cursor.move(to: keys.id, reveals: false) }
            file.open(courseId: courseId, plan: plan, navigation: navigation, openURL: openURL)
        }) {
            let linked = isLink(local: local)
            NewCourseMaterialLabel(
                title: title(local: local),
                symbol: Symbol.file(fileName: resource.title, isFolder: resource.isFolder, isLink: linked),
                tint: tokens.fileKindColor(fileName: resource.title, isFolder: resource.isFolder, isLink: linked, past: isPast),
                titleLines: titleLines, leading: leading, markers: markers(local: local),
                downloading: model.downloadStates[resource.id] == .downloading && model.fileSaves[resource.id] == nil,
                isPast: isPast
            )
        }
        .help(resource.title)
        .contextMenu { actions(local: local) }
        .accessibilityIdentifier("course.file.\(resource.id)")
    }

    // MARK: Menu

    @ViewBuilder private func actions(local: URL?) -> some View {
        let ext = local?.pathExtension ?? (canFetchFile ? (resource.title as NSString).pathExtension : "")
        NewCourseFileURLButton(action: openExternally(using:)) {
            NewCourseFileOpenLabel(pathExtension: ext, localFile: local)
        }
        .disabled(local == nil && !canFetchFile && file.web == nil && model.absoluteURL(resource.url) == nil)
        Divider()
        Button { copy(title(local: local)) } label: { Label("Copy Title", systemImage: Symbol.copy) }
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
            Button(action: hide.toggle) {
                Label(hide.isHidden ? "Show Again" : "Hide", systemImage: hide.isHidden ? Symbol.unhide : Symbol.hide)
            }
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
    let hover: NewHoverFlag
    let isSaved: Bool

    var body: some View {
        NewFileSaveActions(resource: resource, showsHoverActions: hover.isOn, isSaved: isSaved, drawsOnHover: true)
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
