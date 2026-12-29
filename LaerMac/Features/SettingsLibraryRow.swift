import SwiftUI

/// Where a student gives the address of their own library's search, for a school Laer knows no library of, or instead
/// of the one it knows. An address that would not open is never saved.
struct SettingsLibraryRow: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage private var address: String
    @State private var draft: String?
    @FocusState private var focused: Bool
    private let knowsSchool: Bool

    init(customerId: Int, account: String, schools: [String: String] = LibrarySearchAddress.schools) {
        _address = AppStorage(wrappedValue: "", LibrarySearchAddress.preferenceKey(account: account))
        knowsSchool = schools[String(customerId)] != nil
    }

    private var issue: LibrarySearchAddress.Issue? { draft.flatMap { LibrarySearchAddress($0).issue } }

    private var explanation: String {
        if let issue { return issue.message }
        let word = LibrarySearchAddress.sampleWord
        return knowsSchool
            ? String(localized: "To use another library, search it for “\(word)” and paste the address of the results.")
            : String(localized: "Search your library for “\(word)” and paste the address of the results.")
    }

    var body: some View {
        let colors = SettingsColors(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        SettingsGroup {
            VStack(alignment: .leading, spacing: Space.s8) {
                SettingsRowText(title: String(localized: "Library search"), subtitle: explanation)
                TextField("Library search address", text: Binding(get: { draft ?? address }, set: edit),
                          prompt: Text(knowsSchool ? "Your school’s library" : "https://").foregroundStyle(colors.ui.muted))
                    .labelsHidden()
                    .accessibilityLabel("Library search address")
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .focusEffectDisabled()
                    .font(.system(size: TypeScale.control))
                    .padding(.horizontal, Space.s8)
                    .frame(height: Size.control)
                    .background(colors.field, in: shape)
                    .overlay { shape.strokeBorder(issue != nil ? colors.ui.courseOverdue : colors.edge, lineWidth: issue != nil || focused ? 1 : 0.5) }
            }
            .padding(.horizontal, SettingsMetrics.inset)
            .padding(.vertical, Space.s12)
        }
    }

    private func edit(_ text: String) {
        draft = text
        guard issue == nil else { return }
        address = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
