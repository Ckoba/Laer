import AppKit
import Combine
import LaerCore
import SwiftUI

/// The status item builds a native menu at the start of each tracking session.
@MainActor
final class NewMenuBar: NSObject, NSMenuDelegate {
    private let model: AppModel
    private var statusItem: NSStatusItem?
    private var preferences: AnyCancellable?
    private var showWindow: (() -> Void)?
    private var roomRefresh: Task<Void, Never>?
    private var roomSession: CollectionSession?
    private var weekEvents: [Date: [CalendarEvent]] = [:]
    private static let lectureLimit = 4

    init(model: AppModel) {
        self.model = model
    }

    func connect(showWindow: @escaping () -> Void) {
        self.showWindow = showWindow
        guard preferences == nil else { return }
        preferences = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
        updateStatusItem()
    }

    private func updateStatusItem() {
        let defaults = UserDefaults.standard
        let visible = defaults.object(forKey: LaerScenePreferences.showsMenuBarKey) as? Bool ?? true
        if visible, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = image(Symbol.course, description: "Laer")
            item.button?.setAccessibilityLabel("Laer")
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            item.menu = menu
            statusItem = item
        } else if !visible, let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
            roomRefresh?.cancel()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populate(menu, now: .now)
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard case .ready = model.authState else { return }
        model.menuBarOpened()
        guard roomRefresh == nil else { return }
        roomRefresh = Task { [weak self] in
            await self?.refreshRooms(now: .now)
            self?.roomRefresh = nil
        }
    }

    func populate(_ menu: NSMenu, now: Date) {
        menu.removeAllItems()
        switch model.authState {
        case .ready:
            addLectures(to: menu, now: now)
            if model.account?.school.links.isEmpty == false {
                menu.addItem(.separator())
                let links = NSMenu(title: String(localized: "Links"))
                links.autoenablesItems = false
                for link in model.account?.school.links ?? [] {
                    let entry = item(link.title) { [model] in model.open(link) }
                    entry.image = image(link.icon)
                    entry.isEnabled = link.url != nil
                    links.addItem(entry)
                }
                let entry = NSMenuItem(title: links.title, action: nil, keyEquivalent: "")
                entry.submenu = links
                menu.addItem(entry)
            }
        case .choosingSite, .signingIn:
            menu.addItem(item(String(localized: "Sign In…")) { [weak self] in self?.showWindow?() })
        case .launching:
            menu.addItem(unavailable(String(localized: "Loading account…")))
        }

        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Open Laer")) { [weak self] in self?.showWindow?() })
        let quit = item(String(localized: "Quit Laer")) { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func addLectures(to menu: NSMenu, now: Date) {
        let lectures = model.account?.content.upcomingLectures(limit: Self.lectureLimit, now: now) ?? []
        guard let next = lectures.first else {
            let hasCourses = !(model.account?.courses.active ?? []).isEmpty
            let state = (hasCourses ? model.account?.content.upcomingPlansState : model.account?.courses.state) ?? CollectionState()
            let title: String
            switch state.phase {
            case .loading: title = String(localized: "Loading lectures…")
            case .failed: title = String(localized: "Lectures unavailable")
            case .idle:
                if state.lastSuccess == nil || state.isIncomplete {
                    title = String(localized: "Lectures unavailable")
                } else {
                    title = hasCourses ? String(localized: "No upcoming lectures") : String(localized: "No active courses")
                }
            }
            menu.addItem(unavailable(title))
            return
        }

        menu.addItem(lectureItem(next, now: now))
        for reading in next.readings {
            let entry = readingItem(reading, lecture: next)
            entry.indentationLevel = 1
            menu.addItem(entry)
        }

        let later = lectures.dropFirst()
        if !later.isEmpty { menu.addItem(.separator()) }
        for lecture in later {
            let entry = lectureItem(lecture, now: now)
            let readings = lecture.readings
            if !readings.isEmpty {
                let submenu = NSMenu(title: entry.title)
                submenu.autoenablesItems = false
                for reading in readings {
                    submenu.addItem(readingItem(reading, lecture: lecture))
                }
                submenu.addItem(.separator())
                submenu.addItem(openLectureItem(String(localized: "Show in Laer"), lecture: lecture))
                entry.submenu = submenu
                entry.target = nil
                entry.action = nil
                entry.representedObject = nil
            }
            menu.addItem(entry)
        }
    }

    private func lectureItem(_ lecture: UpcomingLecture, now: Date) -> NSMenuItem {
        let course = lecture.course.shortTitle
        let initials = NewHomeNames.initials(course, locale: .current).nonEmpty ?? course
        let event = calendarEvent(for: lecture)
        let room = event.flatMap { ScheduledEventText(event: $0, courses: [lecture.course]).room }
        let title = [initials, timeLabel(for: lecture, event: event, now: now), room]
            .compactMap { $0 }
            .map(oneLine)
            .joined(separator: " · ")
        let entry = openLectureItem(title, lecture: lecture)
        entry.toolTip = course
        return entry
    }

    private func timeLabel(for lecture: UpcomingLecture, event: CalendarEvent?, now: Date) -> String? {
        guard let start = realDate(event?.fromDate) ?? lecture.start else { return nil }
        if event == nil, case .range = PlanOrder.lectureTiming(lecture.plan, now: now) {
            return StudyDates.lecture(lecture.plan, now: now)
        }
        if let end = realDate(event?.toDate) ?? lecture.plan.stop, start <= now, now < end {
            return String(localized: "Now")
        }

        let calendar = Calendar.current
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        let sameDay = calendar.isDate(now, inSameDayAs: start)
        let interval = start.timeIntervalSince(now)
        if sameDay, interval > 0, interval < 3600 {
            let relative = RelativeDateTimeFormatter()
            relative.unitsStyle = .abbreviated
            let minutes = Int((interval / 60).rounded(.up))
            return relative.localizedString(from: DateComponents(minute: minutes))
        }
        let clock = style.hour().minute()
        if sameDay { return start.formatted(clock) }
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: start)).day
        return start.formatted((0..<7).contains(offset ?? 7) ? clock.weekday(.abbreviated) : clock.day().month(.abbreviated))
    }

    private func openLectureItem(_ title: String, lecture: UpcomingLecture, reading: PlanPreview.Element? = nil) -> NSMenuItem {
        let session = CollectionSession(model)
        return item(title) { [weak self] in
            guard let self, session.isCurrent(self.model) else { return }
            self.model.navigation.openMenuBarLecture(lecture, reading: reading)
            self.showWindow?()
        }
    }

    private func readingItem(_ reading: PlanPreview.Element, lecture: UpcomingLecture) -> NSMenuItem {
        let title = reading.title?.nonEmpty ?? String(localized: "Material")
        // A file shows without its extension, as in every file row of the window; a link's title is shown as written.
        let shown = reading.isResource == false ? title : NewMaterialFileRow.displayName(title)
        let entry = openLectureItem(shown, lecture: lecture, reading: reading)
        let key = Resource(planElement: reading, courseId: lecture.course.courseId).id
        if model.account?.files.states[key] == .downloading {
            entry.image = image(Symbol.appUpdate, description: String(localized: "Downloading"))
            entry.toolTip = String(localized: "Downloading")
        } else {
            let symbol = reading.isResource == false ? Symbol.link : Symbol.file(extension: (title as NSString).pathExtension)
            entry.image = image(symbol)
            if model.account?.files.saved[key] != nil {
                entry.state = .on
                entry.toolTip = String(localized: "Saved")
            }
        }
        return entry
    }

    /// The plan feed carries no rooms. Only use calendar locations for events matched to these plans.
    func refreshRooms(now: Date) async {
        guard case .ready = model.authState else { return }
        let session = CollectionSession(model)
        await model.account?.content.loadActivePlans()
        guard !Task.isCancelled, session.isCurrent(model) else { return }
        let starts = (model.account?.content.upcomingLectures(limit: Self.lectureLimit, now: now) ?? []).compactMap(\.start)
        let weeks = Set(starts.map { ScheduleWeek.start(of: $0) })
        if roomSession != session {
            roomSession = session
            weekEvents = [:]
        }
        weekEvents = weekEvents.filter { weeks.contains($0.key) }
        for week in weeks.sorted() {
            let saved = await model.cachedWeekEvents(weekContaining: week)
            guard !Task.isCancelled, session.isCurrent(model) else { return }
            if let saved { weekEvents[week] = saved.records }
            guard SnapshotFreshness.isDue(lastSuccess: saved?.lastSuccess, now: now) else { continue }
            let result = await model.loadWeekEvents(weekContaining: week)
            guard !Task.isCancelled, session.isCurrent(model) else { return }
            if case .loaded(let events, let isComplete) = result, isComplete || weekEvents[week] == nil {
                weekEvents[week] = events
            }
        }
    }

    private func calendarEvent(for lecture: UpcomingLecture) -> CalendarEvent? {
        guard let start = lecture.start else { return nil }
        let week = ScheduleWeeks.Request(weekContaining: start, model: model)
        let refreshed = roomSession == CollectionSession(model) ? weekEvents[week.start] : nil
        let events = refreshed ?? model.scheduleWeeks.cachedEvents(for: week) ?? []
        return events.lazy.filter { event in
            ScheduledEventText(event: event, courses: [lecture.course]).courseId == lecture.course.courseId
                && self.model.account?.content.plan(for: event, courseId: lecture.course.courseId)?.id == lecture.plan.id
        }.min {
            abs(($0.fromDate ?? .distantFuture).timeIntervalSince(start))
                < abs(($1.fromDate ?? .distantFuture).timeIntervalSince(start))
        }
    }

    private func item(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let entry = NSMenuItem(title: oneLine(title), action: #selector(performItem(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = action
        return entry
    }

    private func unavailable(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    @objc private func performItem(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }

    private func image(_ symbol: String, description: String? = nil) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        return image
    }

    private func oneLine(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct ConnectNewMenuBar: ViewModifier {
    let menuBar: NewMenuBar
    let delegate: LaerAppDelegate
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            let showWindow: () -> Void = {
                openWindow(id: "main")
                NSApp.activate()
            }
            menuBar.connect(showWindow: showWindow)
            delegate.showWindow = showWindow
        }
    }
}
