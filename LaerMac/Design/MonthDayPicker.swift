import SwiftUI

/// One month to pick a day from. The system's calendar always marks a day, and that reads as chosen; here none is
/// until one is picked. Today is only named in red.
struct MonthDayPicker: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    let title: String
    let day: Date?
    let now: Date
    let set: (Date) -> Void
    /// The month looked at; nil for the chosen day's, or this one.
    @State private var month: Date?

    static let cell: CGFloat = 24
    static let width = cell * 7

    private var style: Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }
    /// Where the arrow keys start: the chosen day, or today, while its month is shown, else the first of the month shown.
    private var cursor: Date {
        let start = day ?? now
        guard let month, !calendar.isDate(month, equalTo: start, toGranularity: .month) else { return start }
        return calendar.dateInterval(of: .month, for: month)?.start ?? start
    }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let shown = month ?? cursor
        VStack(spacing: Space.s4) {
            HStack(spacing: 0) {
                Text(shown.formatted(style.month(.wide).year()))
                    .font(NewUITokens.font(.secondary, .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.s4)
                step(-1, from: shown, symbol: Symbol.back, label: "Previous month")
                step(1, from: shown, symbol: Symbol.forward, label: "Next month")
            }
            .padding(.leading, Space.s4)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(weekdays.enumerated()), id: \.offset) { _, name in
                        Text(name).frame(width: Self.cell, height: Self.cell)
                    }
                }
                .foregroundStyle(tokens.muted)
                .accessibilityHidden(true)
                // Six weeks for every month, so nothing under it moves.
                let days = days(of: shown)
                ForEach(0..<6, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            if let date = days[week * 7 + column] {
                                button(date, tokens: tokens)
                            } else {
                                Color.clear.frame(width: Self.cell, height: Self.cell)
                            }
                        }
                    }
                }
            }
            .font(NewUITokens.font(.secondary))
            .monospacedDigit()
        }
        .frame(width: Self.width)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onMoveCommand { direction in
            let days = switch direction {
            case .left: -1
            case .right: 1
            case .up: -7
            case .down: 7
            @unknown default: 0
            }
            if let next = calendar.date(byAdding: .day, value: days, to: cursor) { pick(next) }
        }
        .onKeyPress(keys: [.return, .space]) { _ in
            pick(cursor)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func pick(_ date: Date) {
        month = date
        set(calendar.startOfDay(for: date))
    }

    private func step(_ offset: Int, from shown: Date, symbol: String, label: LocalizedStringKey) -> some View {
        NewHomeButton(action: { month = calendar.date(byAdding: .month, value: offset, to: shown) }) {
            Image(systemName: symbol)
                .font(NewUITokens.font(.secondary, .medium))
                .frame(width: Self.cell, height: Self.cell)
        }
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private func button(_ date: Date, tokens: NewUITokens) -> some View {
        let chosen = day.map { calendar.isDate(date, inSameDayAs: $0) } == true
        let today = calendar.isDate(date, inSameDayAs: now)
        return NewHomeButton(
            keyboardFocused: focused && !chosen && calendar.isDate(date, inSameDayAs: cursor), shaped: chosen, radius: Self.cell / 2,
            action: { pick(date) }
        ) {
            Text(date.formatted(style.day()))
                .fontWeight(chosen || today ? .semibold : .regular)
                .foregroundStyle(chosen ? tokens.canvas : today ? tokens.courseOverdue : tokens.text)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
                .frame(width: Self.cell, height: Self.cell)
        }
        .background(chosen ? tokens.text : .clear, in: Circle())
        // The arrow keys reach every day, so Tab goes past them in one step.
        .focusable(false)
        .accessibilityLabel(date.formatted(style.weekday(.wide).day().month(.wide).year()))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var weekdays: [String] {
        var named = calendar
        named.locale = locale
        let names = named.veryShortStandaloneWeekdaySymbols
        return (0..<names.count).map { names[($0 + calendar.firstWeekday - 1) % names.count] }
    }

    /// Six weeks of the month, empty where a day belongs to another one.
    private func days(of date: Date) -> [Date?] {
        guard let first = calendar.dateInterval(of: .month, for: date)?.start,
              let count = calendar.range(of: .day, in: .month, for: first)?.count else { return Array(repeating: nil, count: 42) }
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        return (0..<42).map { index in
            (lead..<(lead + count)).contains(index) ? calendar.date(byAdding: .day, value: index - lead, to: first) : nil
        }
    }
}
