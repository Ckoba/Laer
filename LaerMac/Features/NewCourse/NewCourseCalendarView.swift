import LaerCore
import SwiftUI

/// Course → Calendar in the redesigned interface: the course's coming events by day, in the same column, type
/// and flat rows as Course → Updates. Each event carries the course's hue as a thin leading bar, as Home's
/// schedule blocks do, and today's date is red (ui-redesign.md "Look": red marks today's date).
struct NewCourseCalendarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.courseTabActive) private var courseTabActive
    @State private var loader: CollectionLoader<CalendarEvent>

    let course: Course
    let width: CGFloat
    private let courseNames: [String]

    init(course: Course, width: CGFloat) {
        self.course = course
        self.width = width
        courseNames = [course.shortTitle, course.displayTitle, course.title].compactMap { $0 }
        _loader = State(initialValue: CollectionLoader(.courseCalendar(courseId: course.courseId)))
    }

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    var body: some View {
        let groups = days
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                FreshnessLine(state: loader.state)
                if groups.isEmpty {
                    NewCourseTabState(
                        icon: Symbol.calendarMonth,
                        content: .collection(loader.state, empty: "No events", failed: "Events couldn’t be loaded")
                    ) { await loader.refresh(using: model) }
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    heading(group.day)
                        .padding(.top, index == 0 ? 0 : Space.s24)
                        .padding(.bottom, Space.s4)
                    ForEach(group.events) { event in
                        // Bleed like an update row, so the bar and the day heading share an edge.
                        row(event)
                            .padding(.horizontal, -Space.rowInset)
                        if event.id != group.events.last?.id {
                            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                                .padding(.leading, Self.barWidth + Space.s12)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            // Under the course name, like Resources and Updates, so every tab of one head shares a leading edge.
            .newCourseListColumn(width: width)
            .padding(.bottom, Space.s16)
        }
        .contentMargins(.top, NewCourseHead.band + NewCourseHead.fade, for: .scrollContent)
        .foregroundStyle(tokens.text)
        .task {
            async let events: Void = loader.load(using: model)
            async let plans: Void = model.loadPlans(courseId: course.courseId)
            _ = await (events, plans)
        }
        .refreshAction(active: courseTabActive) { await loader.refresh(using: model) }
        .accessibilityIdentifier("course.calendar")
    }

    private static let barWidth: CGFloat = 3

    private func heading(_ day: Date?) -> some View {
        guard let day else {
            return Text("Undated")
                .font(NewUITokens.font(.body, .semibold))
                .foregroundStyle(tokens.text)
                .accessibilityAddTraits(.isHeader)
        }
        let isToday = calendar.isDateInToday(day)
        let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
            .weekday(.wide).day().month(.wide)
        return Text(day.formatted(style))
            .font(NewUITokens.font(.body, .semibold))
            .foregroundStyle(isToday ? tokens.courseOverdue : tokens.text)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func row(_ event: CalendarEvent) -> some View {
        NewHomeButton(radius: Radius.m, action: {
            Task { await navigation.openScheduledEvent(event, courseId: course.courseId) }
        }) {
            label(event)
        }
        .accessibilityElement(children: .combine)
    }

    private func label(_ event: CalendarEvent) -> some View {
        let plan: PlanPreview? = if case .plan(let match) = model.planMatch(for: event, courseId: course.courseId) { match } else { nil }
        let (title, location) = Self.naming(event, plan: plan, courseNames: courseNames)
        return HStack(alignment: .top, spacing: Space.s12) {
            Capsule()
                .fill(tokens.courseColors(for: course.id).hue)
                .frame(width: Self.barWidth)
                .accessibilityHidden(true)
            // As wide as the widest range in this locale, so every title starts on one edge.
            ZStack(alignment: .leading) {
                Text(CourseEventText.widestRange).hidden()
                Text(CourseEventText.time(event))
            }
            .font(NewUITokens.font(.caption))
            .foregroundStyle(tokens.muted)
            .monospacedDigit()
            .lineLimit(2)
            .fixedSize()
            .padding(.top, Space.s2)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(title)
                    .font(NewUITokens.font(.body))
                    .foregroundStyle(tokens.text)
                    .lineLimit(2)
                if let location {
                    Label(location, systemImage: Symbol.room)
                        .labelStyle(NewCourseCalendarInlineLabel())
                        .font(NewUITokens.font(.caption))
                        .foregroundStyle(tokens.muted)
                        .lineLimit(1)
                }
                if let materials = plan.flatMap(materialsCue) {
                    Label(materials, systemImage: Symbol.attach)
                        .labelStyle(NewCourseCalendarInlineLabel())
                        .font(NewUITokens.font(.caption))
                        .foregroundStyle(tokens.muted)
                        .lineLimit(1)
                }
                if let text = event.eventDescription, !text.isEmpty {
                    Text(RichTextCache.preview(text))
                        .font(NewUITokens.font(.caption))
                        .foregroundStyle(tokens.muted)
                        .lineLimit(3)
                        // A reading measure inside the full-width row, as an Updates post's text keeps.
                        .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Space.s8)
        .padding(.horizontal, Space.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A row's title and place. With a matching plan the row is named after it, as the lecture is in Plans, and the
    /// place is read as Home reads it: never the course's own name, which some timetables give as the location
    /// while the room sits in the event's title.
    static func naming(_ event: CalendarEvent, plan: PlanPreview?, courseNames: [String]) -> (title: String, room: String?) {
        let location = event.displayLocation.flatMap { location in
            let short = Course.shortName(location)
            let isCourse = courseNames.contains {
                Course.shortName($0).compare(short, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            return location.isEmpty || isCourse ? nil : location
        }
        guard let name = NewCourseText.oneLine(plan?.name).nonEmpty else {
            let title = CourseEventText.title(event, courseNames: courseNames)
            return (title, location == title ? nil : location)
        }
        return (name, location ?? event.title.flatMap(ScheduledEventText.room(inTitle:)))
    }

    /// "3 materials" when the event opens one plan (the match a click makes, from plans already in memory) that
    /// lists files or readings; nothing when there is no match, an ambiguous one, or nothing posted.
    private func materialsCue(_ plan: PlanPreview) -> String? {
        let count = Self.materialCount(plan, site: model.site?.baseURL)
        guard count > 0 else { return nil }
        return count == 1 ? String(localized: "1 material") : String(localized: "\(count) materials")
    }

    /// What the plan's own list shows: its files plus each reading (not the teacher's headings over them) and a note that is
    /// only a web address.
    static func materialCount(_ plan: PlanPreview, site: URL?) -> Int {
        let readings = (plan.columns ?? []).reduce(0) { $0 + NewCourseReading.rows(in: $1, site: site).count { !$0.isLabel } }
        let link = plan.planDescription.map(PlainText.tidied).flatMap(NewCourseReading.webAddress) == nil ? 0 : 1
        return (plan.elements ?? []).count + readings + link
    }

    /// The course's events by day. A group's `day` is nil for events the response gave no start date.
    struct DayGroup: Equatable {
        var day: Date?
        var events: [CalendarEvent]
    }

    private var days: [DayGroup] { Self.groups(loader.records, calendar: calendar) }

    /// Dated events by day in time order, then (as a group of their own) the events with no start date.
    static func groups(_ events: [CalendarEvent], calendar: Calendar) -> [DayGroup] {
        let dated = events.filter { $0.fromDate != nil }
        let grouped = Dictionary(grouping: dated) { calendar.startOfDay(for: $0.fromDate!) }
        var groups = grouped.keys.sorted().map { day in
            DayGroup(day: day, events: grouped[day]!.sorted { ($0.fromDate ?? .distantPast) < ($1.fromDate ?? .distantPast) })
        }
        let undated = events.filter { $0.fromDate == nil }
        if !undated.isEmpty { groups.append(DayGroup(day: nil, events: undated)) }
        return groups
    }
}

/// A small glyph before caption text, a few points from it.
private struct NewCourseCalendarInlineLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.s4) {
            configuration.icon.font(.system(size: GlyphSize.micro))
            configuration.title
        }
    }
}
