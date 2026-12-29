import SwiftUI

struct SettingsColors {
    let scheme: ColorScheme

    private var dark: Bool { scheme == .dark }
    @MainActor var ui: NewUITokens { NewUITokens(scheme: scheme) }
    var canvas: Color { Color(white: dark ? 0.086 : 0.937) }
    var card: Color { Color(white: dark ? 0.137 : 1) }
    var button: Color { Color(white: dark ? 0.21 : 1) }
    var field: Color { Color(white: dark ? 0.107 : 0.97) }
    /// Control and card edges; Increase Contrast lifts them to the new interface's 3:1 hairline.
    @MainActor var edge: Color { ui.increaseContrast ? ui.hairline : (dark ? Color.white : .black).opacity(dark ? 0.14 : 0.18) }
    var shadow: Color { .black.opacity(dark ? 0.28 : 0.08) }
    var switchOff: Color { dark ? Color(white: 0.29) : Color(white: 0.84) }
    var switchKnob: Color { Color(white: dark ? 0.92 : 1) }
    var onPrimary: Color { dark ? canvas : .white }
    var segment: Color { dark ? Color(white: 0.27) : .white }
    var briefsTile: Color {
        dark ? Color(red: 0x83 / 255, green: 0x5C / 255, blue: 0xB9 / 255)
             : Color(red: 0x7F / 255, green: 0x58 / 255, blue: 0xB5 / 255)
    }
}

/// One inset and row height for every Settings row, so labels, rules and course rows share a leading edge.
enum SettingsMetrics {
    static let inset: CGFloat = Space.cardPad
    static let rowHeight: CGFloat = 40
    static let buttonHeight: CGFloat = Size.controlSmall
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        let colors = SettingsColors(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: Radius.popover, style: .continuous)
        VStack(spacing: 0, content: content)
            .background {
                shape.fill(colors.card)
                    .shadow(color: colors.shadow, radius: 3, x: 0, y: 2)
                    .shadow(color: colors.shadow.opacity(0.5), radius: 8, x: 0, y: 5)
            }
            .overlay { shape.strokeBorder(colors.ui.hairline, lineWidth: 0.5).allowsHitTesting(false) }
    }
}

struct SettingsRow<Control: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String?
    var icon: String?
    var iconTint: Color?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: Space.s12) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: GlyphSize.control, weight: iconTint == nil ? .regular : .medium))
                    .foregroundStyle(iconTint == nil ? NewUITokens(scheme: scheme).text : .white)
                    .frame(width: Size.controlSmall, height: Size.controlSmall)
                    .background(iconTint ?? NewUITokens(scheme: scheme).tint,
                                in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                    .accessibilityHidden(true)
            }
            SettingsRowText(title: title, subtitle: subtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.horizontal, SettingsMetrics.inset)
        .padding(.vertical, Space.s6)
        .frame(minHeight: SettingsMetrics.rowHeight)
    }
}

struct SettingsRowText: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title)
                .lineLimit(2)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: TypeScale.caption))
                    .foregroundStyle(NewUITokens(scheme: scheme).muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SettingsRule: View {
    @Environment(\.colorScheme) private var scheme
    var inset: CGFloat = SettingsMetrics.inset

    var body: some View {
        NewUITokens(scheme: scheme).hairline
            .frame(height: 0.5)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// A push button. A destructive one has a red label, never a red fill (ui-redesign.md "Look").
struct SettingsTextButton: View {
    @Environment(\.colorScheme) private var scheme
    let title: LocalizedStringKey
    var destructive = false
    let action: () -> Void

    var body: some View {
        let colors = SettingsColors(scheme: scheme)
        SettingsButton(fill: colors.button, edge: colors.edge, action: action) {
            Text(title)
                .font(.system(size: TypeScale.control, weight: .medium))
                .foregroundStyle(destructive ? colors.ui.courseOverdue : colors.ui.text)
                .padding(.horizontal, Space.s12)
                .frame(height: SettingsMetrics.buttonHeight)
        }
    }
}

/// One of several buttons the keyboard reaches as a group, where the arrow keys choose.
struct SettingsButtonGroup {
    let selected: Bool
    let focused: Bool
}

struct SettingsButton<Label: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool
    @State private var hovered = false

    var fill: Color = .clear
    var edge: Color = .clear
    var radius: CGFloat = Radius.m
    var focus: FocusState<Bool>.Binding?
    var focusFill: Color?
    var group: SettingsButtonGroup?
    /// The button has a shape at rest, as a segment of a switch does, so the pointer adds no fill. One with a `fill` says so by it.
    var shaped = false
    var role: ButtonRole?
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        Button(role: role, action: action, label: label)
            .buttonStyle(Style(
                fill: fill, edge: edge, radius: radius, tokens: tokens,
                focusFill: focusFill ?? (group?.selected == true ? tokens.selection : tokens.focus),
                focused: (focus?.wrappedValue ?? focused) || group.map { $0.selected && $0.focused } == true, hovered: hovered && isEnabled && !shaped && fill == .clear
            ))
            .focusable(group == nil, interactions: .activate)
            .focusEffectDisabled()
            .focused(focus ?? $focused)
            .highlightOnHover { hovered = $0 }
            .opacity(isEnabled ? 1 : 0.46)
    }

    private struct Style: ButtonStyle {
        let fill: Color
        let edge: Color
        let radius: CGFloat
        let tokens: NewUITokens
        let focusFill: Color
        let focused: Bool
        let hovered: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .background {
                    shape.fill(fill)
                        .overlay {
                            shape.fill(overlay(pressed: configuration.isPressed))
                        }
                }
                .overlay { shape.strokeBorder(edge, lineWidth: 0.5).allowsHitTesting(false) }
                .contentShape(shape)
        }

        private func overlay(pressed: Bool) -> Color {
            if focused { return focusFill }
            if pressed { return tokens.press }
            return hovered ? tokens.hover : .clear
        }
    }
}

struct SettingsSwitch: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool

    let title: String
    @Binding var isOn: Bool

    var body: some View {
        let colors = SettingsColors(scheme: scheme)
        Button {
            let animation = NewHomeInput.pointerAnimation(
                Motion.pop, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
            )
            NewHomeInput.animate(animation) { isOn.toggle() }
        } label: {
            Capsule()
                .fill(isOn ? colors.ui.sentBubble : colors.switchOff)
                .overlay {
                    Capsule()
                        .fill(focused ? (isOn ? colors.ui.sentInk : colors.ui.text).opacity(0.17) : .clear)
                }
                .overlay {
                    Circle()
                        .fill(isOn ? colors.ui.sentInk : colors.switchKnob)
                        .frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                        .offset(x: isOn ? 7 : -7)
                }
                .frame(width: 32, height: 18)
                .frame(minWidth: 32, minHeight: Size.controlSmall)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(interactions: .activate)
        .focusEffectDisabled()
        .focused($focused)
        .opacity(isEnabled ? 1 : 0.46)
        .accessibilityRepresentation {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
        }
    }
}
