import AppKit
import SwiftUI

/// Laer's preferences, in the standard Settings window (⌘,).
struct SettingsView: View {
    var initialPane: RedesignedSettingsView.Pane = .general

    var body: some View {
        // The redesigned Settings replaces the old ones in both interfaces (owner, 9 Dec 2026).
        RedesignedSettingsView(initialPane: initialPane)
            .appliesAppearance()
    }
}

/// The person's choice of light or dark, for every Laer window.
enum Appearance: String, CaseIterable {
    case system, light, dark

    static let key = "LaerAppearance"

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Sets the whole app's appearance, so the main window, file viewer and menu bar window follow it.
    /// UI tests keep the system's, so RootView's test appearance decides there.
    @MainActor func apply() {
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-LaerUITestReset"), !arguments.contains("-LaerUITestAppearance") else { return }
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension View {
    /// Applies the stored appearance now and whenever it changes.
    func appliesAppearance() -> some View { modifier(AppearanceApplier()) }
}

private struct AppearanceApplier: ViewModifier {
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    func body(content: Content) -> some View {
        content.onChange(of: appearance, initial: true) { appearance.apply() }
    }
}

enum HomeInterface: Equatable {
    static let preferenceKey = "LaerUseNewUI"
    /// What someone who never chose gets (owner, 23 Dec 2026). A choice of Classic is stored and stays.
    /// It is never written for them, because a stored choice is one way Laer knows an earlier install.
    static let newIsDefault = true

    static func usesNewUI(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) == nil ? newIsDefault : defaults.bool(forKey: preferenceKey)
    }

    case classic, redesigned

    init(usesNewUI: Bool) {
        self = usesNewUI ? .redesigned : .classic
    }
}

extension View {
    func confirmsLocalDataRemoval(isPresented: Binding<Bool>, model: AppModel) -> some View {
        alert("Sign out and remove local data?", isPresented: isPresented) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out and Remove Local Data", role: .destructive) {
                Task { await model.signOut(removeLocalData: true) }
            }
        } message: {
            Text("This deletes saved files, course data, search indexes, lecture briefs, and the exam plan from this Mac.")
        }
    }

    /// The menu's Change Institution… asks with Settings' own words before signing out.
    func confirmsInstitutionChange(isPresented: Binding<Bool>, model: AppModel) -> some View {
        let request = SettingsConfirmation.institution
        return alert(Text(request.title), isPresented: isPresented) {
            Button("Cancel", role: .cancel) {}
            Button(request.action) { Task { await model.changeInstitution() } }
        } message: {
            Text(request.message)
        }
    }
}
