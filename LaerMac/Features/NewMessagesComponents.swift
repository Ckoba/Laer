import LaerCore
import SwiftUI

extension NewUITokens {
    /// A received bubble: a grey wash over the Messages canvas.
    var receivedBubble: Color { text.opacity(scheme == .dark ? 0.10 : 0.06) }

    /// What the signed-in person sent, and the Send button. A fixed blue, so white text on it passes
    /// 4.5:1 whatever accent the Mac uses.
    var sentBubble: Color {
        scheme == .dark ? Color(red: 0x2F / 255, green: 0x6F / 255, blue: 0xDB / 255)
                        : Color(red: 0x0B / 255, green: 0x5F / 255, blue: 0xCC / 255)
    }

    var sentInk: Color { .white }

    /// Active unread-filter icon on Messages glass, lifted in dark mode to pass 3:1 over selected glass.
    var unreadFilterBlue: Color {
        scheme == .dark ? Color(red: 0x6A / 255, green: 0xA3 / 255, blue: 0xFF / 255) : sentBubble
    }

    /// Person and group circles: a solid course hue. Light mode puts white initials on it. In dark mode no
    /// fill passes both 3:1 against every row state and 4.5:1 for white initials, so the fill is the hue taken
    /// 15% toward black (less glare) and the initials are the same hue taken 85% toward black, not flat black.
    func messageAvatar(for seed: Int) -> (fill: Color, ink: Color) {
        let hue = courseSwatch(at: seed).hue
        guard scheme == .dark else { return (hue, .white) }
        let base = NSColor(hue)
        func toward(_ fraction: CGFloat) -> Color { Color(nsColor: base.blended(withFraction: fraction, of: .black) ?? base) }
        return (toward(0.15), toward(0.85))
    }
}

extension EnvironmentValues {
    /// The Messages page is as narrow as beside a document at half screen, where its text gets the room that margins and
    /// message buttons have elsewhere.
    @Entry var messagesAreNarrow = false
}

extension View {
    /// A floating control: Liquid Glass where the system has it, else a material, edged with a 0.5 hairline
    /// like the palette and the plan overview. No backing under the glass (ui-redesign.md "Look").
    func newMessagesGlass<S: InsettableShape>(_ shape: S) -> some View {
        modifier(NewMessagesGlassSurface(shape: shape))
    }
}

private struct NewMessagesGlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S

    func body(content: Content) -> some View {
        content.newUIGlass(in: shape, edged: false)
        .overlay {
            shape.strokeBorder(NewUITokens(scheme: scheme).glassHairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

/// The back button at the head of a narrow Messages pane, hung into the page's leading margin.
struct NewMessagesBackButton: View {
    /// The height of a pane's top bar, which holds this button when there is one.
    static let barHeight: CGFloat = 44
    let action: () -> Void

    var body: some View {
        NewHomeButton(radius: Radius.m, action: action) {
            Image(systemName: Symbol.back).font(.system(size: GlyphSize.control, weight: .semibold))
                .frame(width: Size.control, height: Size.control)
        }
        .accessibilityLabel("Back to conversations")
        .padding(.leading, -Space.s6)
    }
}

/// Clears an unsent reply or new message. Named in words: a lone trash glyph, the same as a message's Delete, read as
/// deleting the conversation.
struct NewMessagesDiscardButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.messagesAreNarrow) private var narrow
    let action: () -> Void

    var body: some View {
        NewHomeButton(radius: Radius.m, action: action) {
            Text(narrow ? "Discard" : "Discard draft")
                .font(NewUITokens.font(.secondary, .medium))
                .foregroundStyle(NewUITokens(scheme: scheme).muted)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Space.s8)
                .frame(height: Size.control)
        }
        .accessibilityLabel("Discard draft")
    }
}

/// The circle beside a conversation: the person, the group's initials or a people glyph.
struct NewMessagesBadge: View {
    @Environment(\.colorScheme) private var scheme
    let badge: NewMessagesText.Badge
    let colorSeed: Int
    var size: CGFloat = 32

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        Group {
            switch badge {
            case .person(let name, let imageURL):
                Avatar(name: name, imageURL: imageURL, size: size,
                       colors: tokens.messageAvatar(for: Avatar.tintSeed(name)))
            case .group(let initials):
                circle(tokens) { Text(initials).font(.system(size: max(TypeScale.micro, size * 0.34), weight: .semibold)) }
            case .people:
                circle(tokens) { Image(systemName: Symbol.people).symbolRenderingMode(.hierarchical).font(.system(size: max(GlyphSize.control, size * 0.42), weight: .regular)) }
            }
        }
        .accessibilityHidden(true)
    }

    private func circle<Content: View>(_ tokens: NewUITokens, @ViewBuilder _ content: () -> Content) -> some View {
        let colors = tokens.messageAvatar(for: colorSeed)
        return content()
            .foregroundStyle(colors.ink)
            .frame(width: size, height: size)
            .background(colors.fill, in: Circle())
    }
}
