import LaerCore
import SwiftUI

/// Home's column when it is too narrow for a week grid, as beside the reader at half screen. The lecture
/// card keeps the top, so its title and files stay readable (owner, December 2026: "a narrow column with
/// the open lecture's files stays beside it"); under it, one day's lectures as a list with ‹ • › to move
/// between days. Choosing a lecture fills the card, as clicking a block in the grid does.
enum NewHomeCompanion {
    /// Below this width five day columns cannot show a time and a course, so the day list takes the grid's place.
    static let maxWidth: CGFloat = 360
    static let gap: CGFloat = 16
    static let headerHeight: CGFloat = 36
    static let rowHeight: CGFloat = 52
    /// Rows the card and the list share the window for before the list scrolls.
    static let rowsBeforeScrolling = 6

    static func isCompact(width: CGFloat) -> Bool { width < maxWidth }

    /// Height the list wants: its header and a full set of rows, whatever the day holds, so the card above
    /// never resizes for the day's content, only for the window.
    static let agendaNeed = headerHeight + rowHeight * CGFloat(rowsBeforeScrolling)

    /// The day to list in the week starting `weekStart`. `preferred` (the day last chosen, or the lecture
    /// shown) when that week holds it; otherwise today when the week holds today, else the same weekday.
    /// The list is always in the week Home displays, even when the lecture or the stored day is in another.
    static func shownDay(preferred: Date, weekStart: Date, now: Date, calendar: Calendar) -> Date {
        let end = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart
        func holds(_ date: Date) -> Bool { date >= weekStart && date < end }
        let day = calendar.startOfDay(for: preferred)
        if holds(day) { return day }
        let today = calendar.startOfDay(for: now)
        if holds(today) { return today }
        let offset = calendar.dateComponents([.day], from: ScheduleWeek.start(of: day, calendar: calendar), to: day).day ?? 0
        return calendar.date(byAdding: .day, value: min(max(offset, 0), 6), to: weekStart) ?? weekStart
    }
}

/// The narrow column once the session has ended with no saved week or lecture. It names what is missing and
/// what restores it; the session banner above carries the Sign in button.
struct NewHomeCompanionUnsaved: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    /// Says what is missing only; the session banner above owns the Sign in instruction.
    static let detail = String(localized: "No saved week to show")

    var body: some View {
        let tokens = model.newUITokens(scheme: scheme)
        VStack(alignment: .leading, spacing: Space.s4) {
            Text("Schedule unavailable")
                .font(NewUITokens.font(.control, .semibold))
                .foregroundStyle(tokens.text)
            Text(Self.detail)
                .font(NewUITokens.font(.secondary))
                .foregroundStyle(tokens.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Space.s8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.redesigned.unsaved")
    }
}

struct NewHomeCompanionAgenda: View {
    @FocusState private var focusedEvent: String?
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    let day: Date
    let blocks: [ScheduleBlock]
    /// The displayed week's load: a spinner while it first loads, Retry when it failed, and "Nothing scheduled"
    /// only once the week has been read.
    let state: CollectionState
    let hasResult: Bool
    /// False when the session has ended and nothing is saved: the controls would only step through empty days.
    let showsControls: Bool
    let isToday: Bool
    let selectedID: String?
    let now: Date
    let select: (ScheduleBlock) -> Void
    let controls: NewHomeSchedule.WeekControls
    let retry: () -> Void

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                // The full weekday where it fits, then the short one, then the day alone; the last form shortens
                // rather than push the controls away, as a long locale's names can.
                ViewThatFits(in: .horizontal) {
                    dayTitle(.wide)
                    dayTitle(.abbreviated)
                    dayTitle(.abbreviated, month: false)
                    dayTitle(.abbreviated, month: false, fixed: false)
                }
                Spacer(minLength: Space.s8)
                if showsControls {
                    NewSchedulePeriodButtons(actions: controls, isToday: isToday, dayLabels: true)
                }
            }
            .frame(height: NewHomeCompanion.headerHeight)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        status
                        ForEach(blocks) { block in row(block).id(block.id) }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: focusedEvent) { _, id in
                    if let id { NewHomeInput.animate(nil) { proxy.scrollTo(id) } }
                }
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down,
                          let current = blocks.firstIndex(where: { $0.id == focusedEvent }) else { return }
                    let next = current + (direction == .down ? 1 : -1)
                    guard blocks.indices.contains(next) else { return }
                    NewHomeInput.animate(nil) {
                        focusedEvent = blocks[next].id
                        select(blocks[next])
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Schedule")
        .accessibilityIdentifier("home.redesigned.schedule")
    }

    private func dayTitle(_ weekday: Date.FormatStyle.Symbol.Weekday, month: Bool = true, fixed: Bool = true) -> some View {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(weekday).day()
        return Text(day.formatted(month ? style.month(.abbreviated) : style))
            .font(NewUITokens.font(.control, .semibold))
            .foregroundStyle(tokens.text)
            .lineLimit(1)
            .fixedSize(horizontal: fixed, vertical: false)
            .accessibilityAddTraits(.isHeader)
    }

    /// What the rows cannot say: a failed read (with the saved day kept under it), a first load, or an empty day.
    @ViewBuilder private var status: some View {
        if case .failed(let message) = state.phase, message != AppModel.signedOutMessage {
            VStack(alignment: .leading, spacing: Space.s6) {
                Text("Schedule couldn’t be loaded")
                    .font(NewUITokens.font(.secondary))
                    .foregroundStyle(tokens.muted)
                    .fixedSize(horizontal: false, vertical: true)
                NewUIEmptyAction(title: "Retry", small: true, action: retry)
                    .accessibilityIdentifier("home.redesigned.schedule.retry")
            }
            .help(message)
            .padding(.vertical, Space.s8)
        } else if blocks.isEmpty {
            if hasResult, state.lastSuccess != nil {
                Text("Nothing scheduled")
                    .font(NewUITokens.font(.control))
                    .foregroundStyle(tokens.muted)
                    .padding(.top, Space.s8)
            } else {
                EmptyState(state: state, empty: "Nothing scheduled", wraps: true, quietUnderSessionBanner: true)
            }
        }
    }

    private func row(_ block: ScheduleBlock) -> some View {
        let text = ScheduledEventText(event: block.event, courses: model.account?.courses.all ?? [])
        let ended = block.end <= now
        let hasNewMaterial = model.hasNewHomeMaterial(
            in: model.account?.content.plan(for: block.event, courseId: text.courseId), courseId: text.courseId)
        let time = block.isAllDay ? String(localized: "All day")
            : block.end > block.start ? StudyDates.timeRange(block.start, block.end) : StudyDates.time(block.start)
        return NewHomeButton(
            selected: block.id == selectedID, keyboardFocused: focusedEvent == block.id,
            eventState: block.id == selectedID ? .selected : ended ? .past : .upcoming,
            itemFocus: ($focusedEvent, block.id), action: { select(block) }
        ) {
            HStack(alignment: .center, spacing: 10) {
                Capsule()
                    .fill(text.courseId.map { tokens.courseColors(for: $0).hue } ?? tokens.muted)
                    .frame(width: 3)
                    .padding(.vertical, 2)
                    .opacity(ended ? 0.5 : 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s4) {
                        Text(text.heading)
                            .font(NewUITokens.font(.content, .semibold))
                            .foregroundStyle(ended ? tokens.muted : tokens.text)
                            .lineLimit(2)
                        if hasNewMaterial {
                            Image(systemName: Symbol.material)
                                .font(.system(size: GlyphSize.micro))
                                .foregroundStyle(tokens.muted)
                                .accessibilityHidden(true)
                        }
                    }
                    HStack(spacing: Space.s4) {
                        Text(time).fixedSize()
                        if let room = text.room {
                            Text(verbatim: "·").accessibilityHidden(true)
                            Text(room).truncationMode(.middle)
                        }
                    }
                    .font(NewUITokens.font(.secondary))
                    .foregroundStyle(tokens.muted)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.s8)
            .padding(.vertical, Space.s6)
            .frame(maxWidth: .infinity, minHeight: NewHomeCompanion.rowHeight - 2, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: [text.heading, time, text.room, hasNewMaterial ? String(localized: "New material") : nil]
            .compactMap { $0 }.joined(separator: ", ")))
    }
}
