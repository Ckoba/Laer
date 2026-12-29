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

/// A file row's icon, name and markers.
private struct NewCourseMaterialLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let symbol: String
    let tint: Color
    let leading: CGFloat
    /// Room at the end for the save control, which lies over the row.
    let trailing: CGFloat
    let markers: [(symbol: String, label: String)]
    let downloading: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Space.s8) {
            Image(systemName: symbol)
                .font(.system(size: GlyphSize.row))
                .foregroundStyle(tint)
                .frame(width: 18, height: 20)
                .accessibilityHidden(true)
            // One line stands in the middle of its icon.
            name.frame(minHeight: 20)
            if downloading {
                ProgressView().controlSize(.mini).accessibilityLabel("Downloading")
            }
        }
        .frame(maxWidth: .infinity, minHeight: NewCourseResourcesView.rowHeight - Space.s8, alignment: .leading)
        .padding(.leading, leading)
        .padding(.trailing, trailing)
        .padding(.vertical, Space.s4)
    }

    private var name: some View {
        let tokens = NewUITokens(scheme: scheme)
        return markers.reduce(Text(title)) { text, marker in
            let glyph = Text(Image(systemName: marker.symbol)).font(.system(size: GlyphSize.micro)).foregroundColor(tokens.muted)
            // No break before the mark: it wraps with the last word, never alone.
            return Text("\(text)\u{00A0}\u{00A0}\(glyph)")
        }
        .font(NewUITokens.font(.body))
        .foregroundStyle(tokens.text)
        .lineLimit(2)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(([title] + markers.map(\.label)).joined(separator: ", "))
    }
}

/// A file in Resources: kind icon, name without extension and markers right after the name.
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
    /// The rows sit one icon column in per level, in the row's own leading padding.
    var leading: CGFloat = Space.rowInset
    /// Set on top-level rows, which the person may hide.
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

    private var localFile: URL? {
        file.web == nil ? model.account?.files.localFileURL(for: resource.id) : nil
    }

    /// The name without its extension, when the extension says what kind of file it is.
    static func title(of file: NewCourseFile, _ resource: Resource, isSaved: Bool) -> String {
        if file.web != nil { return resource.title }
        let hasKnownExtension = FileOpen.Classification(resource).showsFileActions || isSaved
        return hasKnownExtension ? NewMaterialFileRow.displayName(resource.title) : resource.title
    }

    private func offersSave(isSaved: Bool) -> Bool {
        file.web == nil && file.element?.isResource != false && NewFileSaveActions.isOffered(for: resource, isSaved: isSaved, model: model)
    }

    private func label(isSaved: Bool) -> NewCourseMaterialLabel {
        let resource = resource
        // As in Home: anything that is neither a folder nor a file of a known type is a link.
        let isLink = file.web != nil || (!resource.isFolder && !FileOpen.Classification(resource).showsFileActions && !isSaved)
        var markers: [(symbol: String, label: String)] = []
        if file.isHomework { markers.append((Symbol.homework, String(localized: "Homework"))) }
        if isSaved { markers.append((Symbol.saved, String(localized: "Saved"))) }
        return NewCourseMaterialLabel(
            title: Self.title(of: file, resource, isSaved: isSaved),
            symbol: Symbol.file(fileName: resource.title, isFolder: resource.isFolder, isLink: isLink),
            tint: tokens.fileKindColor(fileName: resource.title, isFolder: resource.isFolder, isLink: isLink),
            leading: leading, trailing: offersSave(isSaved: isSaved) ? NewCourseResourcesView.controlInset + NewFileSaveActions.width : Space.rowInset, markers: markers,
            downloading: model.account?.files.states[resource.id] == .downloading && model.account?.files.saving[resource.id] == nil
        )
    }

    var body: some View {
        let _ = NewCourseRenders.note(.file, item: "\(resource.id) \(file.element?.id ?? 0) \(file.web?.absoluteString ?? "")")
        // The row keeps its own keyboard focus: a list-wide focus value read by every row would redraw all of
        // them whenever focus moves. It also looks for its saved file on disk once per drawing.
        let local = localFile
        // The control lies over the end of the row, so the row's one fill runs past it.
        openButton(local: local).overlay(alignment: .trailing) {
            if file.web == nil, file.element?.isResource != false {
                NewFileSaveActionsOnHover(resource: resource, hover: hover.flag, isSaved: local != nil,
                                          deferControls: deferControls)
                    .padding(.trailing, NewCourseResourcesView.controlInset)
            }
        }
        .onHover { over in
            hover.flag.isOn = over
            // Rows sliding under a still pointer while the person scrolls do not start looking up their links.
            if file.web == nil, !(over && NewCourseScrolling.isLive) { model.account?.files.links.pointer(resource, isOver: over) }
        }
    }

    private func openButton(local: URL?) -> some View {
        NewCourseFileOpenButton(resourceID: file.web == nil ? resource.id : nil, keys: keys, rowHover: hover.flag, action: { openURL in
            if let keys {
                keys.cursor.move(to: keys.id, reveals: false)
                keys.cursor.opened = keys.id
                // Return on a web link closes no file, so what it asked for would wait for this one.
                keys.cursor.returnsFocus = false
            }
            file.open(courseId: courseId, plan: nil, navigation: navigation, openURL: openURL)
        }) {
            label(isSaved: local != nil)
        }
        .help(resource.title)
        .contextMenu { NewCourseFileMenu(file: file, courseId: courseId, local: local, hide: hide) }
        .accessibilityIdentifier("course.file.\(resource.id)")
    }
}

/// What a right-click on a file offers. Built when the menu opens, not whenever the row is.
struct NewCourseFileMenu: View {
    @Environment(AppModel.self) private var model
    let file: NewCourseFile
    let courseId: Int
    /// The saved copy the row found on disk.
    let local: URL?
    var hide: NewCourseHideAction?
    /// The citation the file belongs to, for a reading in a plan.
    var reference: String?

    private var resource: Resource {
        var resource = file.resource
        resource.courseId = courseId
        return resource
    }
    private var canFetchFile: Bool {
        file.web == nil && FileOpen.Classification(resource).opensAsFile && file.element?.isResource != false
            && model.account?.files.states[resource.id] != .websiteOnly
    }

    var body: some View {
        let ext = local?.pathExtension ?? (canFetchFile ? (resource.title as NSString).pathExtension : "")
        NewCourseFileURLButton(action: openExternally(using:)) {
            NewCourseFileOpenLabel(pathExtension: ext, localFile: local)
        }
        .disabled(local == nil && !canFetchFile && file.web == nil && model.absoluteURL(resource.url) == nil)
        Divider()
        if let reference { CopyReferenceButton(reference: reference) }
        if reference == nil || file.web == nil {
            Button { copy(NewCourseFileRow.title(of: file, resource, isSaved: local != nil)) } label: { Label("Copy Title", systemImage: Symbol.copy) }
        }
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
            if model.account?.files.localFileURL(for: resource.id) == nil, canFetchFile { await model.account?.files.download(resource) }
            guard session.isCurrent(model) else { return }
            if let local = model.account?.files.localFileURL(for: resource.id) {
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
struct NewCourseFileOpenButton<Label: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let resourceID: String?
    let keys: (cursor: NewCourseListCursor, id: String)?
    var radius = Radius.m
    /// Set by a row with a control over its end: the fill then follows the pointer over the whole row, the control too.
    var rowHover: NewHoverFlag?
    let action: (OpenURLAction) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        let isOn = keys.map { $0.cursor.mark(for: $0.id).isOn } ?? false
        let isSelected = resourceID != nil && model.reader.item?.id == resourceID
        NewHomeButton(
            selected: isSelected, keyboardFocused: isOn, radius: radius, hoverFill: rowHover == nil ? nil : .clear,
            action: {
                // Plans narrows as the first click opens its file, which puts another file under the second.
                if !NewHomeInput.isRepeatedClick { action(openURL) }
            }
        ) {
            label
        }
        .background { if let rowHover, !isSelected, !isOn { NewCourseRowHoverFill(hover: rowHover) } }
        .background { if isOn, let keys { NewCourseRowReveal(cursor: keys.cursor, id: keys.id) } }
    }
}

/// A Resources row's hover fill. It alone reads the hover, so pointing at a row redraws only this and the control.
struct NewCourseRowHoverFill: View {
    @Environment(\.colorScheme) private var scheme
    let hover: NewHoverFlag

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
            .fill(hover.isOn ? NewUITokens(scheme: scheme).hover : .clear)
            .fadesOut(hover.isOn)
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
struct NewFileSaveActionsOnHover: View {
    let resource: Resource
    @Environment(AppModel.self) private var model
    @State private var reached = false
    let hover: NewHoverFlag
    let isSaved: Bool
    let deferControls: Bool
    /// One small place that also shows the file's state, for a plan's closer rows.
    var isCompact = false

    private var hasFailure: Bool {
        if case .failed = model.account?.files.states[resource.id] { return true }
        return false
    }

    var body: some View {
        if deferControls && !reached && !hover.isOn && model.account?.files.saving[resource.id] == nil && !hasFailure {
            if NewFileSaveActions.isOffered(for: resource, isSaved: isSaved, model: model) {
                Color.clear.frame(width: NewFileSaveActions.width, height: Size.controlSmall)
            }
        } else {
            // Keep the control once mounted so leaving the row cannot dismiss a confirmation.
            NewFileSaveActions(resource: resource, showsHoverActions: hover.isOn, isSaved: isSaved, drawsOnHover: true, isCompact: isCompact)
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
