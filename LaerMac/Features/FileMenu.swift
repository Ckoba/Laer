import AppKit
import LaerCore
import SwiftUI

/// Everything except Close lives here.
struct FileMenu: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    let item: ViewerItem
    let onToggleFull: (() -> Void)?
    let usesNewUI: Bool
    let controller: PDFController?
    @Environment(\.openURL) private var openURL
    @AppStorage(ReaderPageAppearance.key) private var pageAppearance = ReaderPageAppearance.matchAppearance
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    private var source: URL { model.shownURL(for: item) ?? URL(fileURLWithPath: "/") }
    private var converted: URL? { model.office.pdf(for: item.id, source: item.fileURL) }
    private var showsOriginal: Bool { model.office.showsOriginal(item.id) }

    private var targetSize: CGFloat { usesNewUI ? ReaderChrome.actionTarget : Size.controlSmall }
    private var idleColor: Color { usesNewUI ? .readerChromeSecondary : .textMuted }

    var body: some View {
        Menu {
            if usesNewUI { redesignedItems } else { classicItems }
        } label: {
            Image(systemName: Symbol.actions)
                .symbolRenderingMode(.hierarchical)
                .font(usesNewUI ? Type.t13 : .system(size: 13))
                .foregroundStyle(isHovering || (usesNewUI && isFocused) ? Color.text : idleColor)
                .frame(width: targetSize, height: targetSize)
                .background {
                    if usesNewUI {
                        Capsule().fill(isHovering || isFocused ? Color.hover : Color.clear)
                    } else {
                        RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(isHovering ? Color.hover : Color.clear)
                    }
                }
                .contentShape(Rectangle())
        }
        // A plain button menu keeps the label's own colour, so the dots match the icon buttons beside them.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(Color.textMuted)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .focused($isFocused)
        .overlay {
            if isFocused && !usesNewUI {
                RoundedRectangle(cornerRadius: Radius.m + 2, style: .continuous)
                    .strokeBorder(Color.accent, lineWidth: 2)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .highlightOnHover { isHovering = $0 }
        .accessibilityLabel("File actions")
        .help("File actions")
    }

    @ViewBuilder private var classicItems: some View {
        Button(model.viewerIsFull ? "Exit full size" : "Full size") {
            if let onToggleFull { onToggleFull() } else { model.setReaderFull(!model.viewerIsFull) }
        }
        if item.supportsPDFConversion, converted != nil {
            Button(showsOriginal ? "View as PDF" : (item.isWord ? "View as Word" : "View as PowerPoint")) {
                model.office.setShowsOriginal(!showsOriginal, for: item.id)
            }
        }
        Divider()
        Button("Copy file", action: copyFile)
        Button("Show in Finder") {
            guard let named = ViewerFiles.namedCopy(of: source, title: item.title) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([named])
        }
        // Only known document and media formats open directly; anything else is shown in Finder.
        if let original = item.fileURL, DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: original.pathExtension) {
            Button("Open in default app") { openInDefaultApp(original) }
        }
        Button("Export…") { export() }
    }

    private var originalModeTitle: String {
        if showsOriginal { return String(localized: "View as PDF") }
        if item.isWord { return String(localized: "View as Word") }
        if item.fileURL?.pathExtension.lowercased() == "key" { return String(localized: "View as Keynote") }
        return String(localized: "View as PowerPoint")
    }

    private var resource: Resource? { model.recentFiles.first { $0.id == item.id }?.resource }
    private var websiteURL: URL? { model.absoluteURL(resource?.url) ?? model.absoluteURL(resource?.contentUrl) }

    private var cleanTitle: String { ViewerFiles.baseName(item.title, of: item.fileURL) }

    @ViewBuilder private var redesignedItems: some View {
        Text(item.typeAndSize)
        Divider()
        if item.supportsPDFConversion, converted != nil {
            Button {
                model.office.setShowsOriginal(!showsOriginal, for: item.id)
            } label: {
                Label(originalModeTitle, systemImage: Symbol.swap)
            }
            Divider()
        }
        if let controller, controller.allowsRotation {
            Button {
                if let page = controller.view.currentPage { controller.rotate(pages: [page], by: 90) }
            } label: { Label("Rotate", systemImage: Symbol.rotate) }
            Button { controller.rotate(pages: nil, by: 90) } label: { Label("Rotate All", systemImage: Symbol.rotate) }
            Button(action: controller.resetRotation) { Label("Reset Rotation", systemImage: Symbol.resetRotation) }
                .disabled(!controller.hasRotation)
            Divider()
        }
        if let original = item.fileURL, DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: original.pathExtension) {
            Button { openInDefaultApp(original) } label: {
                Label(NewHomeLectureFileOpen.menuTitle(pathExtension: original.pathExtension, localFile: original),
                      systemImage: Symbol.open)
            }
        }
        Button { copyText(cleanTitle) } label: { Label("Copy Title", systemImage: Symbol.copy) }
        Divider()
        if let original = item.fileURL {
            Button { NSWorkspace.shared.activateFileViewerSelecting([original]) } label: {
                Label("Show in Finder", systemImage: Symbol.showInFinder)
            }
        }
        Button { export() } label: { Label("Export…", systemImage: Symbol.export) }
        Button(action: copyFile) { Label("Copy File", systemImage: Symbol.copy) }
        if controller != nil {
            Divider()
            // The View menu's setting; the checkmark shows the current choice.
            Picker("PDF Page Appearance", selection: $pageAppearance) {
                ForEach(ReaderPageAppearance.allCases, id: \.self) { choice in
                    Label(choice.title, systemImage: choice.symbol).tag(choice)
                }
            }
            .pickerStyle(.inline)
        }
        if let websiteURL {
            Divider()
            Button { openURL(websiteURL) } label: { Label("Open on the website", systemImage: Symbol.open) }
        }
        Divider()
        Button { showsReaderControls = false } label: { Label("Hide Reader Controls", systemImage: Symbol.hide) }
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func copyFile() {
        guard let named = ViewerFiles.namedCopy(of: source, title: item.title) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([named as NSURL])
    }

    private func openInDefaultApp(_ original: URL) {
        guard let named = ViewerFiles.namedCopy(of: original, title: item.title) else { return }
        NSWorkspace.shared.open(named)
    }

    /// Office files with a PDF copy ask which to save, starting from the one on screen.
    private func export() {
        let panel = NSSavePanel()
        let name = cleanTitle
        var choices = [source]
        if item.supportsPDFConversion, let converted, let original = item.fileURL {
            choices = showsOriginal ? [original, converted] : [converted, original]
        }
        let picker = ExportFormatPicker(panel: panel, choices: choices)
        panel.nameFieldStringValue = "\(name).\(choices[0].pathExtension)"
        if choices.count > 1 { panel.accessoryView = picker.view }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        // Turned pages leave the app as they look on screen.
        let selected = picker.selected
        if selected.pathExtension.lowercased() == "pdf", let rotated = PDFControllers.rotatedDocument(selected) {
            Task { await FileExport.write(rotated, from: selected, to: destination) }
        } else {
            Task { await FileExport.copy(selected, to: destination) }
        }
    }
}

/// The format menu under the save panel's name field. Picking one swaps the name's extension.
@MainActor
final class ExportFormatPicker: NSObject {
    let view: NSView
    let popup: NSPopUpButton
    private let choices: [URL]
    private weak var panel: NSSavePanel?

    var selected: URL { choices[max(popup.indexOfSelectedItem, 0)] }

    init(panel: NSSavePanel, choices: [URL]) {
        self.panel = panel
        self.choices = choices
        popup = NSPopUpButton(frame: .zero, pullsDown: false)
        let label = NSTextField(labelWithString: "Format:")
        let stack = NSStackView(views: [label, popup])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        view = stack
        super.init()
        for url in choices {
            let ext = url.pathExtension.lowercased()
            let label = if ext == "pdf" {
                "PDF"
            } else if OfficeConversions.isWord(extension: ext) {
                "Word (.\(ext))"
            } else if ext == "key" {
                "Keynote (.key)"
            } else {
                "PowerPoint (.\(ext))"
            }
            popup.addItem(withTitle: label)
        }
        popup.target = self
        popup.action = #selector(changed)
    }

    @objc private func changed() {
        guard let panel else { return }
        var name = panel.nameFieldStringValue as NSString
        // Only a format's own extension goes: "Week 3.1" keeps its number.
        if choices.contains(where: { $0.pathExtension.caseInsensitiveCompare(name.pathExtension) == .orderedSame }) {
            name = name.deletingPathExtension as NSString
        }
        panel.nameFieldStringValue = "\(name).\(selected.pathExtension)"
    }
}
