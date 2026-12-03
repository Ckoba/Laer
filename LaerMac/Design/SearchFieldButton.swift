import SwiftUI

/// A search field that opens the command palette when clicked.
struct SearchFieldButton: View {
    enum FieldSize { case compact, regular }

    var size: FieldSize = .compact
    var identifier = "topbar.search"
    let action: () -> Void
    @State private var isHovering = false

    private var shape: AnyShape {
        // The toolbar's round ends are concentric with the window corner.
        if size == .compact { return AnyShape(Capsule()) }
        return AnyShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s6) {
                Image(systemName: Symbol.search)
                    .font(.system(size: 11, weight: .medium))
                    .accessibilityHidden(true)
                Text("Search")
                    .font(Type.t12)
                    .lineLimit(1)
                Spacer(minLength: Space.s8)
                Text("⌘K")
                    .font(Type.t11)
                    .foregroundStyle(Color.textFaint)
            }
            .foregroundStyle(Color.textMuted)
            .padding(.horizontal, Space.s8 + Space.s2)
            .frame(width: size == .compact ? 280 : nil, height: size == .compact ? Size.controlSmall : Size.control)
            .background(shape.fill(isHovering ? Color.selected : Color.hover))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Search (⌘K)")
        .accessibilityLabel("Search")
        .accessibilityIdentifier(identifier)
    }
}
