import LaerCore
import PDFKit
import QuickLookThumbnailing
import SwiftUI

/// The page the student stopped on, beside the lecture's files: a student knows a document by how it looks.
/// Clicking it opens the file there again.
struct NewHomeResumeCover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    let file: RecentFile
    let page: CGImage
    let size: CGSize

    /// The whole page, as large as fits: a portrait sheet fills the height, a slide the width.
    private var sheet: CGSize {
        let width = CGFloat(max(page.width, 1)), height = CGFloat(max(page.height, 1))
        let fit = min(size.width / width, size.height / height)
        return CGSize(width: (width * fit).rounded(), height: (height * fit).rounded())
    }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
        NewHomeButton(shaped: true, radius: Radius.chip, pressScale: 0.98, action: open) {
            Image(decorative: page, scale: 1)
                .resizable()
                .interpolation(.high)
                // A white sheet at full strength would be the brightest thing on a dark Home.
                .overlay { if scheme == .dark { Color.black.opacity(0.12) } }
                .frame(width: sheet.width, height: sheet.height)
                .clipShape(shape)
                .overlay { shape.strokeBorder(tokens.text.opacity(hovered ? 0.28 : 0.12), lineWidth: 0.5) }
        }
        .highlightOnHover { hovered = $0 }
        .help(file.resource.title)
        .accessibilityLabel("Open \(NewMaterialFileRow.displayName(file.resource.title))")
        .accessibilityIdentifier("home.redesigned.resume")
        .frame(width: size.width, alignment: .topTrailing)
    }

    private func open() { Task { await model.open(file.resource) } }

    /// A page of the copy on this Mac; nil for a link or a file not saved. Only a PDF has pages past the first to
    /// draw; any other file shows its first, as the system draws it. Nil too once cancelled: a page of the file before
    /// may finish after the next one's, and must not take its place.
    static func page(_ index: Int, of url: URL, fitting size: CGSize, scale: CGFloat) async -> CGImage? {
        var page: CGImage?
        if index > 0, url.pathExtension.lowercased() == "pdf" {
            page = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let sheet = PDFDocument(url: url)?.page(at: index) else { return nil }
                let pixels = CGSize(width: size.width * scale, height: size.height * scale)
                return sheet.thumbnail(of: pixels, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
            }.value
        }
        if page == nil {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
            page = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        }
        guard let page, !Task.isCancelled else { return nil }
        latest = (url, index, page)
        return page
    }

    /// Kept so the page is there at once when the student comes back to Home.
    private static var latest: (url: URL, index: Int, page: CGImage)?
    static func ready(_ url: URL, index: Int) -> CGImage? {
        latest.flatMap { $0.url == url && $0.index == index ? $0.page : nil }
    }
}

/// When something happened, as Home's lists print it: "3 hr ago" as in Updates while it is that new, else the time
/// today, "Yesterday", the weekday this week, or the date.
enum NewHomeDateStamp {
    static func label(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if let ago = UpdatesFeedTime.ago(date, now: now, locale: locale, units: .short) { return ago }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(style.hour().minute()) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return relative(days: -1, context: .beginningOfSentence, locale: locale)
        }
        guard !calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) else {
            return date.formatted(style.weekday(.abbreviated))
        }
        return NewCoursePlanTime.day(date, month: .abbreviated, now: now, calendar: calendar, locale: locale)
    }

    /// "today", "yesterday", "12 days ago": the day only, for the middle of a sentence.
    static func inSentence(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        return relative(days: min(days, 0), context: .middleOfSentence, locale: locale)
    }

    static func relative(days: Int, context: Formatter.Context, locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.formattingContext = context
        return formatter.localizedString(from: DateComponents(day: days))
    }
}
