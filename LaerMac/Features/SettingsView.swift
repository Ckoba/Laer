import AppKit
import SwiftUI

/// Laer's preferences, in the standard Settings window (⌘,).
struct SettingsView: View {
    var initialPane: RedesignedSettingsView.Pane = .general

    var body: some View {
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

/// The setting that chose between Classic and the new interface, until Classic went (decision 0043).
/// `LaunchHistory` reads it once as a sign of an earlier install and then removes it.
enum HomeInterface {
    static let preferenceKey = "LaerUseNewUI"
}

extension View {
    /// Asks the app menu's account questions, in Settings' own words. It goes outside `MadeForEachOpening`: an alert
    /// inside is thrown away with the old views while its window opens, often before anyone has seen it.
    func asksAccountQuestions(of model: AppModel) -> some View { modifier(AccountQuestions(model: model)) }
}

private struct AccountQuestions: ViewModifier {
    let model: AppModel
    /// The question on screen. It follows the model's one update later: SwiftUI drops an alert that is asked for in the
    /// same update as its window opens or as another alert leaves, and it does not come up until something else changes.
    @State private var showing: SettingsConfirmation?

    func body(content: Content) -> some View {
        content
            .alert(Text(SettingsConfirmation.localData.title), isPresented: asks(.localData)) {
                Button("Cancel", role: .cancel) {}
                Button("Sign Out and Remove Local Data", role: .destructive) {
                    Task { await model.signOut(removeLocalData: true) }
                }
            } message: {
                Text(SettingsConfirmation.localData.message)
            }
            .alert(Text(SettingsConfirmation.institution.title), isPresented: asks(.institution)) {
                Button("Cancel", role: .cancel) {}
                Button(SettingsConfirmation.institution.action) { Task { await model.changeInstitution() } }
            } message: {
                Text(SettingsConfirmation.institution.message)
            }
            .onAppear { if showing == nil { ask() } }
            .onChange(of: model.accountQuestion) { ask() }
            // A question nobody answered goes with its window, so it never comes up by itself at the next opening.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard (note.object as? NSWindow)?.identifier?.rawValue.hasPrefix("main") == true else { return }
                model.accountQuestion = nil
                showing = nil
            }
    }

    private func ask() {
        showing = nil
        Task { showing = model.accountQuestion }
    }

    private func asks(_ question: SettingsConfirmation) -> Binding<Bool> {
        Binding(get: { showing == question }, set: { isPresented in
            // An alert that has made way leaves the newer question be.
            guard !isPresented, showing == question else { return }
            showing = nil
            if model.accountQuestion == question { model.accountQuestion = nil }
        })
    }
}
