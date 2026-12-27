import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct FileTabCloseTests {
    /// Every target is at least 24 × 24 pt (docs/ui-redesign.md). The × is drawn 16 pt, centred in its target,
    /// and the target sits on top of the tab's own button, so a click around the glyph closes rather than selects.
    @Test func closeButtonTargetIsAtLeast24PointsAndCentredOnTheGlyphBox() async throws {
        try await withTestModel { model in
            model.viewerItem = ViewerItem(id: "tab-a", title: "Alpha.pdf", fileURL: nil)
            model.viewerItem = ViewerItem(id: "tab-b", title: "Beta.pdf", fileURL: nil)
            model.viewerItem = model.viewerTabs.first { $0.id == "tab-a" }
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 80),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FileTabStrip().environment(model).environment(model.navigation).padding(20))
            window.contentView = host
            defer { window.contentView = nil }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
            let elements = AccessibilityTree.elements(in: host)
            let close = try #require(elements.first { AccessibilityTree.label(of: $0) == "Close Alpha.pdf" })
            let tab = try #require(elements.first {
                AccessibilityTree.label(of: $0) == "Alpha.pdf" && $0.accessibilityRole?() == .button
            })
            let target = try #require(close.accessibilityFrame?())
            let tabFrame = try #require(tab.accessibilityFrame?())
            #expect(target.width >= 24 && target.height >= 24, "Close target \(target)")
            // The glyph's box ends one 4 pt gap before the tab's trailing edge.
            #expect(abs(target.midX - (tabFrame.maxX - Space.s4 - Size.icon / 2)) <= 0.5, "Target \(target) in tab \(tabFrame)")
            #expect(abs(target.midY - tabFrame.midY) <= 0.5, "Target \(target) in tab \(tabFrame)")
        }
    }

    /// The title bar's tabs are in a hosting view of their own. Handed the window's surroundings from before macOS asked
    /// for accessibility, they were on screen but missing from what VoiceOver reads.
    @Test func titleBarTabsAreReadWhateverTheWindowHasHeardYet() async throws {
        try await withTestModel { model in
            model.viewerItem = ViewerItem(id: "tab-a", title: "Alpha.pdf", fileURL: nil)
            model.viewerItem = ViewerItem(id: "tab-b", title: "Beta.pdf", fileURL: nil)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 80),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FileTabStrip(inTitleBar: true)
                .environment(\.accessibilityEnabled, false).environment(model).environment(model.navigation))
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func readTabs() -> [String] {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.texts(in: host).filter { ["Alpha.pdf", "Beta.pdf"].contains($0) }
            }
            await waitUntil { readTabs().count == 2 }
            #expect(readTabs() == ["Alpha.pdf", "Beta.pdf"])
        }
    }

    #if DEBUG
    /// In some launches SwiftUI hands the strip on at every step of a divider drag, with nothing in it changed.
    @Test func titleBarTabsHandedOnUnchangedAreLeftAlone() async throws {
        try await withTestModel { model in
            for name in ["Alpha", "Beta", "Gamma"] {
                model.viewerItem = ViewerItem(id: name, title: "\(name).pdf", fileURL: nil)
            }
            var environment = EnvironmentValues()
            environment[AppModel.self] = model
            let view = TitleBarScrollingTabs.TabScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 28))
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            defer { window.contentView = nil }
            /// Whether the row was made anew, for an array of its own as SwiftUI's is.
            @MainActor func makesRow(_ tabs: [ViewerItem], selected: String = "Gamma") -> Bool {
                let before = view.rowsMade
                view.show(tabs.map { $0 }, selectedID: selected, in: environment)
                view.layoutSubtreeIfNeeded()
                return view.rowsMade > before
            }
            var tabs = model.viewerTabs
            #expect(makesRow(tabs))
            for _ in 1...6 { #expect(!makesRow(tabs)) }

            #expect(makesRow(tabs, selected: "Alpha"))
            tabs[1].title = "Renamed.pdf"
            #expect(makesRow(tabs, selected: "Alpha"))
            let width = view.host.frame.width
            tabs.removeLast()
            #expect(makesRow(tabs, selected: "Alpha"))
            #expect(view.host.frame.width < width, "The row should be shorter without the closed tab")
        }
    }

    @Observable final class Surroundings { var changed = false }

    enum Surrounding: CaseIterable {
        case appearance, contrast, textSize, boldText, locale, direction, displayScale, reduceMotion, window, enabled

        func change(_ environment: inout EnvironmentValues) {
            switch self {
            case .appearance: environment.colorScheme = environment.colorScheme == .dark ? .light : .dark
            case .contrast: environment._colorSchemeContrast = environment.colorSchemeContrast == .increased ? .standard : .increased
            case .textSize: environment.dynamicTypeSize = .accessibility1
            case .boldText: environment.legibilityWeight = environment.legibilityWeight == .bold ? .regular : .bold
            case .locale: environment.locale = Locale(identifier: environment.locale.identifier == "nb_NO" ? "en_GB" : "nb_NO")
            case .direction: environment.layoutDirection = environment.layoutDirection == .leftToRight ? .rightToLeft : .leftToRight
            case .displayScale: environment.displayScale += 1
            case .reduceMotion: environment._accessibilityReduceMotion.toggle()
            case .window: environment.controlActiveState = environment.controlActiveState == .key ? .inactive : .key
            case .enabled: environment.isEnabled.toggle()
            }
        }
    }

    /// The tabs are in a hosting view of their own, so what changes around them has to be handed on.
    @Test(arguments: Surrounding.allCases)
    func titleBarTabsFollowTheirSurroundings(_ surrounding: Surrounding) async throws {
        struct Strip: View {
            let surroundings: Surroundings
            let surrounding: Surrounding
            var body: some View {
                let changed = surroundings.changed
                FileTabStrip(inTitleBar: true)
                    .transformEnvironment(\.self) { if changed { surrounding.change(&$0) } }
            }
        }
        try await withTestModel { model in
            model.viewerItem = ViewerItem(id: "tab-a", title: "Alpha.pdf", fileURL: nil)
            model.viewerItem = ViewerItem(id: "tab-b", title: "Beta.pdf", fileURL: nil)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 80),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let surroundings = Surroundings()
            let host = NSHostingView(rootView: Strip(surroundings: surroundings, surrounding: surrounding)
                .environment(model).environment(model.navigation))
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func strip(in view: NSView) -> TitleBarScrollingTabs.TabScrollView? {
                view as? TitleBarScrollingTabs.TabScrollView ?? view.subviews.lazy.compactMap(strip).first
            }
            @MainActor func rowsMade() -> Int {
                host.layoutSubtreeIfNeeded()
                return strip(in: host)?.rowsMade ?? 0
            }
            await waitUntil { rowsMade() > 0 }
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            let before = rowsMade()
            try #require(before > 0)
            surroundings.changed = true
            await waitUntil { rowsMade() > before }
            #expect(rowsMade() > before)
        }
    }
    #endif

    /// A transient popover takes the first click outside it, so a tab ignored a click while its info bubble showed.
    @Test func infoBubbleLeavesClicksToTheTabs() async throws {
        struct Tab: View {
            @State var showsInfo = true
            var body: some View {
                Color.clear.frame(width: 160, height: 28)
                    .modifier(FileTabInfoBubble(isPresented: $showsInfo, title: "Alpha.pdf", detail: "PDF"))
            }
        }
        var bubble: NSPopover?
        let observer = NotificationCenter.default.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: nil) { note in
            let popover = note.object as? NSPopover
            MainActor.assumeIsolated { bubble = popover }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Tab())
        window.orderBack(nil)
        defer { window.close() }
        await waitUntil { bubble?.isShown == true }
        #expect(try #require(bubble).behavior == .applicationDefined)
    }
}
