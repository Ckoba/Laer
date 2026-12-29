import SwiftUI

// MARK: - Spinner

/// Native mini progress indicator. Shows only after 180ms so fast loads never flash it.
struct Spinner: View {
    @State private var isVisible = false

    var body: some View {
        ProgressView()
            .controlSize(.mini)
            .frame(width: Size.iconSmall, height: Size.iconSmall)
            .opacity(isVisible ? 1 : 0)
            .task {
                try? await Task.sleep(for: Motion.spinnerDelay)
                isVisible = true
            }
            .accessibilityElement()
            .accessibilityLabel("Loading")
    }
}

// MARK: - Buttons

/// An icon for common actions with a known shape. The tooltip is `help`
/// when given (a longer or fuller phrase), else the label.
struct IconButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let symbol: String
    private let label: String
    private let help: String?
    private let symbolSize: CGFloat
    private let rotateValue: Int
    private let action: () -> Void

    init(
        _ symbol: String, label: String, help: String? = nil, symbolSize: CGFloat = 13,
        rotateValue: Int = 0, action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.help = help
        self.symbolSize = symbolSize
        self.rotateValue = rotateValue
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .symbolRotateEffect(value: rotateValue, reduceMotion: reduceMotion)
                .font(.system(size: symbolSize, weight: .regular))
                .frame(width: max(Size.icon, symbolSize + 6), height: max(Size.icon, symbolSize + 2))
        }
        .buttonStyle(IconButtonStyle())
        .focusEffectDisabled()
        .help(help ?? label)
        .accessibilityLabel(label)
    }
}

private struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ControlChrome(isPressed: configuration.isPressed, idle: .clear, foreground: nil) {
            configuration.label
                .frame(minWidth: Size.controlSmall, minHeight: Size.controlSmall)
        }
    }
}

/// A navigation link inside a page ("All assignments ›"): accent text, a small trailing chevron.
struct InlineLink: View {
    private let title: String
    private let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            // On the text's baseline, so beside a heading the words share its baseline.
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text(title)
                    .font(Type.t13)
                    .lineLimit(1)
                Image(systemName: Symbol.disclosure)
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        // The fill reaches past the words, so the words keep their place on the text edge.
        .buttonStyle(QuietButtonStyle(foreground: .accent, outset: Space.s4))
        .focusEffectDisabled()
    }
}

/// The website as a fallback inside a ⋯ menu (owner, 8 Dec 2026): one label and one symbol wherever a menu offers it.
struct OpenOnWebsiteItem: View {
    @Environment(\.openURL) private var openURL
    let url: URL

    var body: some View {
        Button { openURL(url) } label: {
            Label("Open on the website", systemImage: Symbol.website)
        }
    }
}

/// A word, for actions that commit, destroy, or have no shape that says them.
struct TextButton: View {
    enum Role { case normal, primary, danger }

    private let title: String
    private let role: Role
    private let action: () -> Void

    init(_ title: String, role: Role = .normal, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(Type.t13).lineLimit(1)
        }
        .buttonStyle(TextButtonStyle(role: role))
        .focusEffectDisabled()
    }
}

private struct TextButtonStyle: ButtonStyle {
    let role: TextButton.Role

    func makeBody(configuration: Configuration) -> some View {
        ControlChrome(
            isPressed: configuration.isPressed,
            idle: role == .primary ? .accentFill : .raised,
            foreground: foreground,
            edged: role != .primary,
            isPrimary: role == .primary
        ) {
            configuration.label
                .padding(.horizontal, Space.s12)
                .frame(height: Size.control)
        }
    }

    private var foreground: Color {
        switch role {
        case .normal: .text
        case .primary: .onAccent
        case .danger: .danger
        }
    }
}

/// Shared hover, pressed, focus and disabled treatment for buttons.
private struct ControlChrome<Label: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var isHovering = false

    let isPressed: Bool
    let idle: Color
    /// Nil means muted at rest and full text colour on hover.
    let foreground: Color?
    var edged = false
    /// A disabled primary button takes the native disabled look: a quaternary grey fill with a
    /// tertiary label, never pale accent.
    var isPrimary = false
    var isSelected = false
    var outset: CGFloat = 0
    var fillInset: CGFloat = 0
    var cornerRadius: CGFloat = Radius.m
    @ViewBuilder let label: () -> Label

    private var isDisabledPrimary: Bool { isPrimary && !isEnabled }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        label()
            .foregroundStyle(isDisabledPrimary ? Color.disabledLabel : foreground ?? (isSelected || isHovering || isPressed ? Color.text : Color.textMuted))
            .padding(.horizontal, outset)
            .padding(.vertical, outset / 2)
            .background(ZStack { shape.fill(isDisabledPrimary ? Color.disabledFill : idle); shape.fill(overlay) }.padding(fillInset))
            .overlay(edged ? shape.strokeBorder(Color.border, lineWidth: 1) : nil)
            .contentShape(fillInset > 0 ? AnyShape(Rectangle()) : AnyShape(shape))
            .highlightOnHover { isHovering = $0 }
            // Keep the label's layout edges when the chrome extends past them.
            .padding(.horizontal, -outset)
            .padding(.vertical, -outset / 2)
            .opacity(isEnabled || isDisabledPrimary ? 1 : 0.4)
    }

    private var overlay: Color {
        if isEnabled, isPressed { return .pressed }
        if isSelected { return .selected }
        if isFocused { return NewUITokens(scheme: scheme).focus }
        // A button with a fill of its own at rest answers the press only.
        return isEnabled && isHovering && idle == .clear ? .hover : .clear
    }
}

// MARK: - Lines

/// One line in the danger colour, placed beside what failed. Full text in the tooltip.
struct ErrorLine: View {
    private let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        // The session banner already asks the person to sign in; one place is enough.
        if text != AppModel.signedOutMessage {
            Text(text)
                .font(Type.t12)
                .foregroundStyle(Color.danger)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(text)
        }
    }
}

/// One muted line for an empty state. No illustration, no box.
struct EmptyLine: View {
    private let text: String
    private let wraps: Bool
    /// `wraps` lets a narrow column show the whole line rather than cut it ("Unavailable until the next…").
    init(_ text: String, wraps: Bool = false) {
        self.text = text
        self.wraps = wraps
    }

    var body: some View {
        Text(text)
            .font(Type.t13)
            .foregroundStyle(Color.textMuted)
            .lineLimit(wraps ? nil : 1)
            .fixedSize(horizontal: false, vertical: wraps)
    }
}

// MARK: - Rows

/// A row that is a button: hover, selected, pressed and a keyboard focus ring.
struct RowButton<Label: View>: View {
    private let selected: Bool
    private let action: () -> Void
    private let label: Label

    init(selected: Bool = false, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.selected = selected
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(RowButtonStyle(selected: selected))
            .focusEffectDisabled()
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct RowButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        RowChrome(isPressed: configuration.isPressed, selected: selected) { configuration.label }
    }
}

private struct RowChrome<Label: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isFocused) private var isFocused
    @Environment(\.rowSelectedFill) private var selectedFill
    @Environment(\.rowHoverFill) private var hoverFill
    @State private var isHovering = false
    let isPressed: Bool
    let selected: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        RowSurface(fill: fill, isFocused: isFocused, label: label)
            .highlightOnHover { isHovering = $0 }
    }

    private var fill: Color? {
        if isPressed { return .pressed }
        if selected { return selectedFill }
        if isFocused { return NewUITokens(scheme: scheme).focus }
        return isHovering ? hoverFill : nil
    }
}

/// A row's rounded fill. As the source list narrows to its icons, the fill becomes an even tile round the icon. It goes by
/// its own width, so a sliding sidebar rebuilds no row.
private struct RowFillShape: Shape {
    let fitsIcon: Bool

    func path(in rect: CGRect) -> Path {
        guard fitsIcon else { return RoundedRectangle(cornerRadius: Radius.m, style: .continuous).path(in: rect) }
        let iconWidth = Size.sidebarIconSlot + 2 * Space.s8
        // 1 at the icons' own width, 0 once a label has room beside them.
        let tile = max(0, min(1, 1 - (rect.width - iconWidth) / iconWidth))
        let margin = Space.s4
        let dx = (iconWidth - Size.sidebarIconSlot) / 2 - margin
        let dy = (rect.height - Size.sidebarIconSlot) / 2 - margin
        // The tile's corner runs parallel to the badge's.
        let radius = Radius.m + (Radius.small + margin - Radius.m) * tile
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect.insetBy(dx: dx * tile, dy: dy * tile))
    }
}

/// The shared row body. In a divided list (`dividedRows()`) a hairline runs under each row and
/// a filled row grows over the line above and its own, so a rounded fill never sits on a line.
private struct RowSurface<Label: View>: View {
    @Environment(\.rowsDivided) private var divided
    @Environment(\.rowSurface) private var surface
    @Environment(\.rowIsListRow) private var isListRow
    @Environment(\.rowVerticalPadding) private var verticalPadding
    @Environment(\.rowFillFitsIcon) private var fitsIcon
    let fill: Color?
    let isFocused: Bool
    @ViewBuilder let label: () -> Label

    /// A `ListRow` has a hairline under it too, drawn by the row itself.
    private var hasLines: Bool { divided || isListRow }

    var body: some View {
        let shape = RowFillShape(fitsIcon: fitsIcon)
        label()
            .padding(.horizontal, Space.s8)
            // A `ListRow` sets its own height (44 minimum) and draws its own hairline.
            .padding(.vertical, isListRow ? 0 : verticalPadding ?? (divided ? Space.s12 : Space.s8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if let fill {
                    // Opaque, so the lines it covers don't show through.
                    ZStack { shape.fill(surface); shape.fill(fill) }
                        .padding(.top, hasLines ? -1 : 0)
                }
            }
            .background(alignment: .bottom) {
                if divided, !isListRow {
                    Rectangle().fill(Color.border).frame(height: 1).padding(.horizontal, Space.s8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
    }
}

extension View {
    /// A row that does nothing on click: the same padding and divider, no hover.
    func plainRow() -> some View {
        RowSurface(fill: nil, isFocused: false) { self }
    }

    /// Rows inside get a hairline between them, and their hover covers it. `surface` is the colour behind the list.
    func dividedRows(on surface: Color = .stage) -> some View {
        environment(\.rowsDivided, true).environment(\.rowSurface, surface)
    }
}

extension EnvironmentValues {
    @Entry var rowsDivided = false
    @Entry var rowSurface: Color = .stage
    /// The selected and hover fills of rows in this container; the source list sets its own, stronger pair.
    @Entry var rowSelectedFill: Color = .selected
    @Entry var rowHoverFill: Color = .hover
    /// The source list: a row's fill hugs its icon while only the icons show.
    @Entry var rowFillFitsIcon = false
    /// Set by `ListRow` around its own `RowButton`.
    @Entry var rowIsListRow = false
    /// Overrides a row's vertical padding (the sidebar's 26pt rows).
    @Entry var rowVerticalPadding: CGFloat? = nil
    /// What a `PageScroll` sits on. The redesigned course sets its canvas, so a tab not yet redesigned has no seam under the head.
    @Entry var pageBackground: Color = .stage
}

// MARK: - List rows and groups

/// A page's section heading: 15pt semibold in the primary label colour, 20pt above and 8pt below,
/// with an optional count after the title in secondary colour, regular weight ("Due 5"),
/// and an optional trailing accessory.
private struct SectionHeader<Trailing: View>: View {
    private let title: String
    private let count: Int?
    private let trailing: Trailing

    init(title: String, count: Int? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
            titleText
                .lineLimit(1)
                // Bold type sits about 1pt inside its frame; pulled back so the heading lines up
                // with the edge of the avatars and icons under it, not 1pt to their right.
                .offset(x: -1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s8)
            trailing
        }
        .padding(.top, Space.s16 + Space.s4)
        .padding(.bottom, Space.s8)
    }

    private var titleText: Text {
        let head = Text(title).font(Type.group).foregroundStyle(Color.text)
        guard let count else { return head }
        return head + Text(" \(count)").font(Type.groupCount).foregroundStyle(Color.textMuted)
    }
}

/// The trailing mark of a file with a copy on disk.
struct SavedMark: View {
    var body: some View {
        Image(systemName: Symbol.saved)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(Color.textMuted)
            .frame(width: Size.icon)
            .help("Saved")
            .accessibilityLabel("Saved")
    }
}

struct CountLabel: View {
    let count: Int

    var body: some View {
        Text(count.formatted())
            .font(Type.t11)
            .monospacedDigit()
            .foregroundStyle(Color.textMuted)
    }
}

/// The trailing mark of a row that opens on the website, where other rows have the chevron.
struct WebsiteMark: View {
    var body: some View {
        Image(systemName: Symbol.website)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.textFaint)
            .help("Opens on the website")
            .accessibilityLabel("Opens on the website")
    }
}

/// One row of a `ListGroup`: a leading accessory, a 13pt title, an optional 12pt secondary subtitle and a
/// right-aligned 12pt metadata column. At least 44pt tall. The whole width is a button.
struct ListRow<Leading: View, Meta: View>: View {
    /// The leading accessory's column: icons and 8pt dots centre in it.
    private static var leadingWidth: CGFloat { 20 }

    let title: String
    let subtitle: String?
    let action: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let meta: Meta

    var body: some View {
        RowButton(action: action) { content }
            .environment(\.rowIsListRow, true)
            // Under the row, so its own fill covers it (and the line above, see `RowSurface`).
            .background(alignment: .bottom) {
                Rectangle()
                    .fill(Color.border)
                    .frame(height: 1)
                    .padding(.leading, Space.s8 + Self.leadingWidth + Space.s8)
                    .padding(.trailing, Space.s8)
            }
            .accessibilityElement(children: .combine)
    }

    private var content: some View {
        // The leading accessory centres on the whole row; the date sits on the title's first line, so a two-line row
        // keeps it beside its title, not between its lines.
        HStack(alignment: .center, spacing: Space.s8) {
            leading
                .frame(width: Self.leadingWidth)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(title)
                        .font(Type.body)
                        .foregroundStyle(Color.text)
                        .lineLimit(2)
                    if let subtitle {
                        Text(subtitle)
                            .font(Type.t12)
                            .foregroundStyle(Color.textMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Space.s8)
                VStack(alignment: .trailing, spacing: Space.s2) { meta }
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.vertical, Space.s8)
        .frame(minHeight: Size.listRow)
    }
}

/// A titled group of `ListRow`s: the `SectionHeader`, then the rows with a hairline inset to
/// the text under each one except the last. Rows and header text line up with the page title;
/// the hover fill reaches 8pt into the gutter.
struct ListGroup<Trailing: View, Content: View>: View {
    private let title: String
    private let count: Int?
    private let trailing: Trailing
    private let content: Content

    init(title: String, count: Int? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: title, count: count) { trailing }
            VStack(alignment: .leading, spacing: 0) { content }
                // The last row's hairline is its bottom point: mask it off.
                .mask(Rectangle().padding(.bottom, 1))
                .padding(.horizontal, -Space.s8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ListGroup where Trailing == EmptyView {
    init(title: String, count: Int? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, count: count, trailing: { EmptyView() }, content: content)
    }
}

/// The box behind a plain text field: `stage` with a hairline, and the accent edge while it has focus,
/// since the plain style drops the system focus ring.
private struct FieldChrome: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        content
            .background(shape.fill(Color.stage))
            .overlay(shape.strokeBorder(isFocused ? Color.accent : Color.borderStrong, lineWidth: isFocused ? 2 : 1))
    }
}

extension View {
    func fieldChrome(focused: Bool) -> some View { modifier(FieldChrome(isFocused: focused)) }
}

/// No fill at rest. Use `outset` for controls whose labels align with a text edge.
/// `fillInset` draws the fill that far inside the label, for a small control with a 24 pt target.
/// Pair with `.focusEffectDisabled()` so the system ring never shows.
struct QuietButtonStyle: ButtonStyle {
    var isSelected = false
    var foreground: Color? = nil
    var outset: CGFloat = 0
    var fillInset: CGFloat = 0
    var cornerRadius: CGFloat = Radius.m

    func makeBody(configuration: Configuration) -> some View {
        ControlChrome(
            isPressed: configuration.isPressed, idle: .clear, foreground: foreground, isSelected: isSelected,
            outset: outset, fillInset: fillInset, cornerRadius: cornerRadius
        ) { configuration.label }
    }
}

