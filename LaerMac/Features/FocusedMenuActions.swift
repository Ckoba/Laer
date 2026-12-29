import SwiftUI

/// SwiftUI can keep the same focused value while the screen supplies new closures.
/// Only a different publisher or a change in menu availability changes equality.
struct FocusedMenuActions<Availability: Equatable, Actions>: Equatable {
    @MainActor final class Handler {
        var actions: Actions

        init(_ actions: Actions) { self.actions = actions }
    }

    let availability: Availability
    private let handler: Handler

    init(availability: Availability, handler: Handler) {
        self.availability = availability
        self.handler = handler
    }

    @MainActor var actions: Actions { handler.actions }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.handler === rhs.handler && lhs.availability == rhs.availability
    }
}

private struct FocusedMenuPublisher<Availability: Equatable, Actions>: ViewModifier {
    typealias Value = FocusedMenuActions<Availability, Actions>

    let keyPath: WritableKeyPath<FocusedValues, Value?>
    let isActive: Bool
    let availability: Availability
    let actions: Actions
    @State private var handler: Value.Handler

    init(
        _ keyPath: WritableKeyPath<FocusedValues, Value?>,
        isActive: Bool = true,
        availability: Availability,
        actions: Actions
    ) {
        self.keyPath = keyPath
        self.isActive = isActive
        self.availability = availability
        self.actions = actions
        _handler = State(initialValue: Value.Handler(actions))
    }

    func body(content: Content) -> some View {
        handler.actions = actions
        return content.focusedSceneValue(keyPath, isActive ? Value(availability: availability, handler: handler) : nil)
    }
}

// For commands whose menu state depends only on whether they are published.
struct NoMenuActionAvailability: Equatable {}

struct HistoryActionAvailability: Equatable {
    let canGoBack: Bool
    let canGoForward: Bool
}

typealias RefreshAction = FocusedMenuActions<NoMenuActionAvailability, @MainActor () async -> Void>
typealias PaletteAction = FocusedMenuActions<NoMenuActionAvailability, @MainActor () -> Void>
typealias UpdateCheckAction = FocusedMenuActions<NoMenuActionAvailability, @MainActor () -> Void>
/// Available with whether the sidebar shows its names.
typealias SidebarAction = FocusedMenuActions<Bool, @MainActor () -> Void>
typealias CourseTabAction = FocusedMenuActions<NoMenuActionAvailability, @MainActor (CourseTab) -> Void>
typealias HistoryActions = FocusedMenuActions<HistoryActionAvailability, (
    back: @MainActor () -> Void,
    forward: @MainActor () -> Void
)>
typealias FileTabActions = FocusedMenuActions<Bool, (
    close: @MainActor () -> Void,
    previous: @MainActor () -> Void,
    next: @MainActor () -> Void,
    show: @MainActor (Int) -> Void
)>

typealias ReaderFindActions = FocusedMenuActions<Bool, (
    open: @MainActor () -> Void,
    step: @MainActor (ReaderFind.Direction) -> Void
)>

typealias ReaderPageActions = FocusedMenuActions<NoMenuActionAvailability, (
    zoom: @MainActor (ReaderZoom) -> Void,
    goToPage: @MainActor () -> Void
)>

extension FocusedValues {
    @Entry fileprivate(set) var refreshCurrent: RefreshAction?
    @Entry fileprivate(set) var openPalette: PaletteAction?
    @Entry fileprivate(set) var checkForUpdate: UpdateCheckAction?
    @Entry fileprivate(set) var sidebar: SidebarAction?
    @Entry fileprivate(set) var courseTab: CourseTabAction?
    @Entry fileprivate(set) var history: HistoryActions?
    @Entry fileprivate(set) var fileTabs: FileTabActions?
    @Entry fileprivate(set) var readerFind: ReaderFindActions?
    @Entry fileprivate(set) var pageFind: ReaderFindActions?
    @Entry fileprivate(set) var readerPage: ReaderPageActions?
}

extension View {
    func refreshAction(active: Bool = true, _ run: @escaping @MainActor () async -> Void) -> some View {
        modifier(FocusedMenuPublisher(\.refreshCurrent, isActive: active, availability: .init(), actions: run))
    }

    func paletteAction(_ run: @escaping @MainActor () -> Void) -> some View {
        modifier(FocusedMenuPublisher(\.openPalette, availability: .init(), actions: run))
    }

    func updateCheckAction(_ run: @escaping @MainActor () -> Void) -> some View {
        modifier(FocusedMenuPublisher(\.checkForUpdate, availability: .init(), actions: run))
    }

    func sidebarAction(isShown: Bool, _ toggle: @escaping @MainActor () -> Void) -> some View {
        modifier(FocusedMenuPublisher(\.sidebar, availability: isShown, actions: toggle))
    }

    func courseTabAction(isActive: Bool, _ select: @escaping @MainActor (CourseTab) -> Void) -> some View {
        modifier(FocusedMenuPublisher(\.courseTab, isActive: isActive, availability: .init(), actions: select))
    }

    func historyActions(
        canGoBack: Bool,
        canGoForward: Bool,
        back: @escaping @MainActor () -> Void,
        forward: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(FocusedMenuPublisher(
            \.history,
            availability: .init(canGoBack: canGoBack, canGoForward: canGoForward),
            actions: (back: back, forward: forward)
        ))
    }

    func readerFindActions(
        available: Bool, canStep: Bool, open: @escaping @MainActor () -> Void,
        step: @escaping @MainActor (ReaderFind.Direction) -> Void
    ) -> some View {
        modifier(FocusedMenuPublisher(\.readerFind, isActive: available, availability: canStep, actions: (open, step)))
    }

    func readerPageActions(
        available: Bool, zoom: @escaping @MainActor (ReaderZoom) -> Void, goToPage: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(FocusedMenuPublisher(\.readerPage, isActive: available, availability: .init(), actions: (zoom, goToPage)))
    }

    func pageFindActions(
        available: Bool, canStep: Bool, open: @escaping @MainActor () -> Void,
        step: @escaping @MainActor (ReaderFind.Direction) -> Void
    ) -> some View {
        modifier(FocusedMenuPublisher(\.pageFind, isActive: available, availability: canStep, actions: (open, step)))
    }

    func fileTabActions(
        isActive: Bool,
        hasOthers: Bool,
        close: @escaping @MainActor () -> Void,
        previous: @escaping @MainActor () -> Void,
        next: @escaping @MainActor () -> Void,
        show: @escaping @MainActor (Int) -> Void
    ) -> some View {
        modifier(FocusedMenuPublisher(
            \.fileTabs,
            isActive: isActive,
            availability: hasOthers,
            actions: (close: close, previous: previous, next: next, show: show)
        ))
    }
}
