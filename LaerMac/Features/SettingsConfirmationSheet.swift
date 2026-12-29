import SwiftUI

enum SettingsConfirmation: String, Identifiable {
    case briefs, online, recognizedText, localData, institution

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .briefs: "Turn off lecture briefs?"
        case .online: "Search itslearning online?"
        case .recognizedText: "Remove recognized text?"
        case .localData: "Sign out and remove local data?"
        case .institution: "Change institution?"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .briefs: "The briefs made on this Mac are deleted. Your saved readings stay."
        case .online: "What you type is sent to your school’s itslearning site."
        case .recognizedText: "Your saved files are kept."
        case .localData: "This deletes saved files, course data, search indexes, lecture briefs, and the exam plan from this Mac."
        case .institution: "You’ll be signed out of your current institution."
        }
    }

    var action: LocalizedStringKey {
        switch self {
        case .briefs: "Turn Off and Delete"
        case .online: "Search Online"
        case .recognizedText: "Remove Text"
        case .localData: "Sign Out and Remove"
        case .institution: "Change Institution"
        }
    }

    var icon: String {
        switch self {
        case .briefs: Symbol.sparkles
        case .online: Symbol.search
        case .recognizedText: Symbol.recognizedText
        case .localData: Symbol.trash
        case .institution: Symbol.institution
        }
    }

    var isDestructive: Bool {
        switch self {
        case .briefs, .recognizedText, .localData: true
        case .online, .institution: false
        }
    }
}

struct SettingsConfirmationSheet: View {
    @Environment(\.colorScheme) private var scheme
    @FocusState private var cancelFocused: Bool
    let request: SettingsConfirmation
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        let colors = SettingsColors(scheme: scheme)
        VStack(alignment: .leading, spacing: Space.s8) {
            Image(systemName: request.icon)
                .font(.system(size: GlyphSize.hero))
                .frame(width: 32, height: 32)
                .background(colors.ui.tint, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
                .accessibilityHidden(true)
            Text(request.title)
                .font(.system(size: TypeScale.subheading, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(request.message)
                .font(.system(size: TypeScale.control))
                .foregroundStyle(colors.ui.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s8) {
                SettingsButton(
                    fill: colors.button, edge: colors.edge, radius: Size.control / 2, focus: $cancelFocused, role: .cancel, action: cancel
                ) {
                    buttonLabel("Cancel")
                }
                .keyboardShortcut(.cancelAction)
                SettingsButton(
                    fill: request.isDestructive ? colors.button : colors.ui.text,
                    edge: request.isDestructive ? colors.edge : .clear, radius: Size.control / 2,
                    focusFill: request.isDestructive ? nil : colors.onPrimary.opacity(0.18),
                    role: request.isDestructive ? .destructive : nil, action: confirm
                ) {
                    buttonLabel(request.action)
                        .foregroundStyle(request.isDestructive ? colors.ui.courseOverdue : colors.onPrimary)
                }
            }
            .padding(.top, Space.s4)
        }
        .padding(Space.s16)
        .frame(width: 344)
        .foregroundStyle(colors.ui.text)
        .defaultFocus($cancelFocused, true)
        // The sheet brings its own shape, edge and shadow, so it takes only the floating surface's fill.
        .presentationBackground { Rectangle().fill(.regularMaterial).overlay(colors.ui.floatingFill) }
    }

    private func buttonLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: TypeScale.control, weight: .medium))
            .padding(.horizontal, Space.s8)
            .frame(maxWidth: .infinity, minHeight: Size.control)
    }
}
