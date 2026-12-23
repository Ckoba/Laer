import SwiftUI

/// The reading surface for native course pages and assignment details: text on the canvas, no card.
struct NewMaterialReader<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true

    let title: String
    let headingID: String
    var website: URL?
    var websiteOnly = false
    var websiteHost: String?
    var showsFind = false
    let onBack: () -> Void
    @ViewBuilder let content: () -> Content

    /// The measure of the text and of the controls above it; the pane's width beyond it is canvas.
    private let sheetWidth = Size.readingMax
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        ScrollView {
            sheet
                .padding(.horizontal, NewUITokens.inset)
                .padding(.top, ReaderChrome.chromeHeight + Space.s8 + (showsFind ? ReaderChrome.findHeight : 0))
                .padding(.bottom, NewUITokens.inset)
                .frame(maxWidth: .infinity)
        }
        .background(tokens.canvas)
        .foregroundStyle(tokens.text)
        .overlay(alignment: .top) { controls }
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: Space.s24) {
            Text(title)
                .font(NewUITokens.font(.title, .semibold))
                .foregroundStyle(tokens.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(headingID)
                .textSelection(.enabled)
            if websiteOnly, let website {
                websiteMessage(website)
            } else {
                content()
            }
        }
        .frame(maxWidth: sheetWidth, alignment: .leading)
    }

    /// Material Laer can't show: a plain line and the one button, on the canvas.
    private func websiteMessage(_ website: URL) -> some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            Group {
                if let websiteHost {
                    Text("This item opens on \(websiteHost).")
                } else {
                    Text("This item opens on the website.")
                }
            }
            .font(NewUITokens.font(.content))
            .foregroundStyle(tokens.cardMuted)
            .fixedSize(horizontal: false, vertical: true)
            websiteButton(website)
        }
    }

    private var controls: some View {
        HStack {
            ReaderActionButton(Symbol.back, label: "Back", help: "Back", action: onBack)
                .frame(width: ReaderChrome.actionHeight, height: ReaderChrome.actionHeight)
                .readerGlass()
            Spacer(minLength: Space.s8)
            if showsReaderControls, !websiteOnly, let website {
                // The website is a fallback, so it sits in a ⋯ menu rather than a button of its own.
                ReaderActionMenu(label: "More") { OpenOnWebsiteItem(url: website) }
                .frame(width: ReaderChrome.actionHeight, height: ReaderChrome.actionHeight)
                .readerGlass()
            }
        }
        .frame(maxWidth: sheetWidth)
        .padding(.horizontal, NewUITokens.inset)
        .frame(height: ReaderChrome.chromeHeight)
    }

    private func websiteButton(_ website: URL) -> some View {
        NewHomeButton(shaped: true) {
            NSWorkspace.shared.open(website)
        } label: {
            Label("Open on the website", systemImage: Symbol.open)
                .font(NewUITokens.font(.menu, .semibold))
                .foregroundStyle(tokens.text)
                .padding(.horizontal, Space.s12)
                .frame(minHeight: ReaderChrome.actionHeight)
                .background(tokens.tint, in: RoundedRectangle(cornerRadius: NewUITokens.controlRadius))
        }
    }
}

/// One attachment in the teacher's reading flow.
struct NewMaterialFileRow: View {
    @Environment(\.colorScheme) private var scheme
    let name: String
    var size: Int64?
    var saved = false
    var websiteOnly = false
    var downloading = false
    var failure: String?
    let action: () -> Void

    /// The name as the teacher uploaded it, before the file extension.
    /// Only a short, plain extension with a letter in it goes; "Chapter 3. Coastal change" and
    /// "Week 3.1" keep their dots.
    /// `nonisolated`: the view type is main-actor isolated, and the closure below
    /// trapped on its executor check when called from off the main actor.
    nonisolated static func displayName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let plain = (1...5).contains(ext.count) && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && ext.contains { $0.isLetter }
        return plain && !base.isEmpty ? base : name
    }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let symbol = Symbol.file(fileName: name)
        NewHomeButton(action: action) {
            HStack(spacing: Space.s8) {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(tokens.fileKindColor(fileName: name))
                    .frame(width: Size.icon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s4) {
                        Text(Self.displayName(name))
                            .font(NewUITokens.font(.content))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        if saved { SavedMark() }
                        if websiteOnly { WebsiteMark() }
                    }
                    if let failure { ErrorLine(failure) }
                }
                Spacer(minLength: 0)
                if downloading { Spinner() }
            }
            .foregroundStyle(tokens.text)
            .frame(minHeight: ReaderChrome.actionHeight, alignment: .leading)
            .padding(.horizontal, Space.s8)
        }
        .padding(.horizontal, -Space.s8)
        .help(size.map { name + " · " + $0.formatted(.byteCount(style: .file)) } ?? name)
    }
}
