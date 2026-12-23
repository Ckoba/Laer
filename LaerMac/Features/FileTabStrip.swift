import SwiftUI

struct FileTabStrip: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    var inTitleBar = false

    var body: some View {
        if inTitleBar {
            ViewThatFits(in: .horizontal) {
                tabsWithAddButton.fixedSize(horizontal: true, vertical: false)
                HStack(spacing: Space.s4) {
                    // Keep the add button visible when the tabs need to scroll.
                    scrollingTitleBarTabs
                    addButton
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) { tabsWithAddButton }
        }
    }

    private var tabsWithAddButton: some View {
        HStack(spacing: Space.s4) {
            tabs()
            addButton
        }
    }

    private var scrollingTitleBarTabs: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s4) { tabs(maxWidth: geometry.size.width) }
                }
                .onChange(of: model.viewerItem?.id, initial: true) { _, selected in
                    if let selected { reader.scrollTo(selected) }
                }
                .onChange(of: geometry.size.width) {
                    if let selected = model.viewerItem?.id { reader.scrollTo(selected) }
                }
            }
        }
        .frame(height: Size.control)
    }

    private func tabs(maxWidth: CGFloat? = nil) -> some View {
        ForEach(model.viewerTabs) { item in
            FileTab(item: item, compact: (maxWidth ?? .infinity) < 110, canCloseLast: inTitleBar && !showsReaderControls)
                .frame(maxWidth: maxWidth)
                .id(item.id)
        }
    }

    private var addButton: some View {
        IconButton(Symbol.newTab, label: "New tab", help: "Open a new tab to find another file") { model.openNewTab() }
            .accessibilityIdentifier("viewer.newTab")
    }
}

private struct FileTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    let item: ViewerItem
    let compact: Bool
    let canCloseLast: Bool
    @State private var isHovering = false
    @State private var showsInfo = false
    @State private var hoverTask: Task<Void, Never>?

    private var isCurrent: Bool { item.id == model.viewerItem?.id }
    private var canClose: Bool { canCloseLast || model.viewerTabs.count > 1 }
    /// The new interface names a file without its extension, as every file row does; the glyph says
    /// its kind and the hover info keeps the full name.
    private var label: String {
        guard usesNewUI, !item.isNewTab, item.websiteURL == nil else { return item.title }
        return NewMaterialFileRow.displayName(item.title)
    }

    var body: some View {
        Button { model.viewerItem = item } label: {
            HStack(spacing: compact ? Space.s4 : Space.s6) {
                if !compact {
                    Image(systemName: item.isNewTab ? Symbol.newTab
                          : item.websiteURL != nil ? Symbol.open : Symbol.file(extension: (item.title as NSString).pathExtension))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.textMuted)
                }
                Text(label)
                    .font(Type.t12)
                    .foregroundStyle(isCurrent ? Color.text : Color.textMuted)
                    .lineLimit(1)
                    .truncationMode(compact ? .tail : .middle)
                    .frame(maxWidth: 150, alignment: .leading)
                if canClose {
                    Color.clear.frame(width: Size.icon, height: Size.icon)
                }
            }
            .padding(.leading, compact ? Space.s4 : Space.s8)
            .padding(.trailing, trailingPadding)
            .frame(height: Size.control)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(isSelected: isCurrent))
        .focusEffectDisabled()
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .overlay(alignment: .trailing) {
            Button {
                model.closeTab(item)
            } label: {
                Image(systemName: Symbol.close)
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: canClose ? Size.controlSmall : 0, height: Size.controlSmall)
            }
            // A round 16 pt hover and press fill inside a 24 pt target, and the glyph turns from muted
            // to text on hover.
            .buttonStyle(QuietButtonStyle(fillInset: Self.closeTargetInset, cornerRadius: Size.icon / 2))
            .focusEffectDisabled()
            .padding(.trailing, trailingPadding - Self.closeTargetInset)
            .opacity(canClose && (isCurrent || isHovering) ? 1 : 0)
            .allowsHitTesting(canClose)
            .help("Close tab")
            .accessibilityLabel("Close \(item.title)")
        }
        .accessibilityElement(children: .contain)
        .onHover { inside in
            isHovering = inside
            hoverTask?.cancel()
            if inside, !item.isNewTab {
                hoverTask = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled { showsInfo = true }
                }
            } else {
                showsInfo = false
            }
        }
        .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(item.title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                Text(item.typeAndSize)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
            }
            .padding(Space.s12)
            .frame(maxWidth: 320, alignment: .leading)
        }
    }

    /// How far the 24 pt close target reaches past the 16 pt glyph box on each side.
    private static let closeTargetInset = (Size.controlSmall - Size.icon) / 2

    private var trailingPadding: CGFloat {
        if compact { return Space.s2 }
        return canClose ? Space.s4 : Space.s8
    }
}
