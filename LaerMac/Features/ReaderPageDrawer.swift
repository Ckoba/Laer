import PDFKit
import SwiftUI

enum ReaderDrawerSection: String, CaseIterable {
    case pages, outline

    var title: LocalizedStringKey {
        switch self {
        case .pages: "Pages"
        case .outline: "Outline"
        }
    }
}

struct ReaderOutlineEntry: Identifiable {
    let id: Int
    let title: String
    let page: Int
    let depth: Int
    let destination: PDFDestination

    static func entries(in document: PDFDocument) -> [Self] {
        guard let root = document.outlineRoot else { return [] }
        var entries: [Self] = []
        var pending: [(PDFOutline, Int)] = [(root, -1)]
        while let (item, depth) = pending.popLast() {
            if depth >= 0, let title = item.label?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
               let destination = item.destination ?? (item.action as? PDFActionGoTo)?.destination,
               let page = destination.page {
                let index = document.index(for: page)
                if index < document.pageCount {
                    entries.append(Self(id: entries.count, title: title, page: index, depth: depth, destination: destination))
                }
            }
            for index in (0..<item.numberOfChildren).reversed() {
                if let child = item.child(at: index) { pending.append((child, depth + 1)) }
            }
        }
        return entries
    }
}

struct ReaderPageDrawer: View {
    @ObservedObject var controller: PDFController
    @Binding var section: ReaderDrawerSection
    @Binding var pinned: Bool
    @Binding var side: ReaderPagesSide
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    /// The count belongs to the page list. An Outline with no entries says so on its own, so the count there would
    /// only repeat what Pages already shows.
    static func showsPageCount(section: ReaderDrawerSection, hasOutline: Bool) -> Bool {
        section == .pages || hasOutline
    }

    var body: some View {
        VStack(spacing: Space.s6) {
            HStack(spacing: Space.s2) {
                ForEach(ReaderDrawerSection.allCases, id: \.self) { choice in
                    NewHomeButton(selected: choice == section, action: {
                        let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
                        NewHomeInput.animate(animation) { section = choice }
                    }) {
                        Text(choice.title)
                            .font(Type.t12)
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .contentShape(Rectangle())
                    }
                }
            }
            HStack(alignment: .center, spacing: Space.s4) {
                if Self.showsPageCount(section: section, hasOutline: !controller.outlineEntries.isEmpty) {
                    Text(controller.pageCountLabel)
                        .font(Type.t12.monospacedDigit())
                        .foregroundStyle(tokens.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: Space.s2) {
                    ReaderActionButton(side.moveSymbol, label: side.moveLabel, help: side.moveLabel) {
                        let animation = NewHomeInput.pointerAnimation(Motion.fast, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
                        NewHomeInput.animate(animation) { side = side.toggled }
                    }
                    .accessibilityIdentifier("viewer.pages.switchSide")
                    ReaderActionButton(pinned ? Symbol.pinFilled : Symbol.pin,
                                       label: pinned ? "Unpin pages drawer" : "Pin pages drawer",
                                       help: pinned ? "Unpin pages drawer" : "Pin pages drawer", selected: pinned) {
                        pinned.toggle()
                    }
                    .accessibilityIdentifier("viewer.pages.pin")
                }
            }
            // The count shares the Outline rows' text edge (their label inset), not the row's own edge.
            .padding(.leading, Space.s8)
            ZStack {
                if section == .pages {
                    ThumbnailContent(pdfView: controller.view, revision: controller.revision,
                                     thumbnailSize: CGSize(width: width - 58, height: 126))
                        .transition(.opacity)
                } else {
                    ReaderOutlineList(controller: controller, entries: controller.outlineEntries, tokens: tokens)
                        .transition(.opacity)
                }
            }
        }
        .padding(Space.s6)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .foregroundStyle(tokens.text)
        .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
            if pinned {
                shape.fill(tokens.canvas)
            } else {
                FloatingSurface(shape: shape, depth: .panel)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages and Outline")
    }
}

/// Holds the rows. The page index is read only by `ReaderOutlineRow`, so a page turn redraws the highlight
/// and not the list.
private struct ReaderOutlineList: View {
    let controller: PDFController
    let entries: [ReaderOutlineEntry]
    let tokens: NewUITokens

    var body: some View {
        // The first row on each page stands for it, found in one pass rather than per row.
        let firstOnPage = Dictionary(entries.map { ($0.page, $0.id) }, uniquingKeysWith: { first, _ in first })
        if entries.isEmpty {
            // Centred in the drawer's free space, as an empty list is elsewhere, not left at the top edge.
            Text("No outline")
                .font(Type.t12)
                .foregroundStyle(tokens.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, Space.s24)
        } else {
            ScrollView {
                LazyVStack(spacing: Space.s2) {
                    ForEach(entries) { entry in
                        ReaderOutlineRow(controller: controller, entry: entry, firstOnPage: firstOnPage[entry.page] ?? entry.id)
                    }
                }
            }
        }
    }
}

private struct ReaderOutlineRow: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var controller: PDFController
    let entry: ReaderOutlineEntry
    /// The outline row that stands for its page: the first one on it.
    let firstOnPage: Int

    var body: some View {
        NewHomeButton(selected: entry.id == firstOnPage && entry.page == controller.pageIndex,
                      action: {
                          model.navigation.leavesPage(in: controller, for: entry.page)
                          controller.view.go(to: entry.destination)
                      }) {
            Text(entry.title)
                .font(Type.t12)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.leading, Space.s8 * CGFloat(min(entry.depth, 3) + 1))
                .padding(.trailing, Space.s4)
                .padding(.vertical, Space.s4)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
        }
        .help(entry.title)
        .accessibilityHint("Go to page \(entry.page + 1)")
    }
}
