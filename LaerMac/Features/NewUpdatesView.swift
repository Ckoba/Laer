import LaerCore
import SwiftUI

struct NewUpdatesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    /// The window's, so a visit starts with the posts the last one showed.
    let loader: UpdatesFeedLoader
    @State private var courseID: Int?

    private struct Request: Equatable {
        let courseIDs: [Int]
        let session: CollectionSession
    }

    private var displayCalendar: Calendar {
        var calendar = calendar
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }

    var body: some View {
        let courses = model.activeCourses
        let ids = courses.map(\.id)
        let selection = ids.contains(where: { $0 == courseID }) ? courseID : nil
        let feed = loader.content(in: model, courseID: selection)
        UpdatesFeedView(feed: feed, courses: courses, courseID: $courseID,
                        calendar: displayCalendar, loader: loader)
        .task(id: Request(courseIDs: ids, session: CollectionSession(model))) {
            await loader.load(using: model)
        }
        .onChange(of: ids) {
            if selection == nil { courseID = nil }
        }
        .refreshAction { await loader.load(using: model, refreshing: true) }
        .onAppear { loader.pageOpened() }
        .onDisappear { loader.pageClosed() }
        .navigationTitle("Updates")
        .accessibilityIdentifier("updates.redesigned")
    }
}

struct UpdatesFeedView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @State private var retrying = false
    let feed: UpdatesFeed
    let courses: [Course]
    @Binding var courseID: Int?
    var now: Date? = nil
    let calendar: Calendar
    let loader: UpdatesFeedLoader

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    private func retry() {
        retrying = true
        Task {
            await loader.retry(using: model)
            retrying = false
        }
    }

    /// Names the courses that failed, a few at a time, so one line stays readable for a long list.
    private var failureText: LocalizedStringKey {
        var names = feed.failedCourses.prefix(3).map(\.shortTitle)
        if feed.failedCourses.count > 3 {
            names.append(String(localized: "\(feed.failedCourses.count - 3) more"))
        }
        let list = names.formatted(.list(type: .and).locale(locale))
        switch (feed.posts.isEmpty, names.isEmpty) {
        case (true, true): return "Updates couldn’t be loaded"
        case (true, false): return "Updates couldn’t be loaded for \(list)"
        case (false, true): return "Some updates couldn’t be refreshed"
        case (false, false): return "Updates couldn’t be refreshed for \(list)"
        }
    }

    var body: some View {
        let initials = SidebarCourseInitials.make(for: model.courses, locale: locale)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.section) {
                    HStack(spacing: Space.s12) {
                        Text("Updates")
                            .font(NewUITokens.font(.title, .semibold))
                            .accessibilityAddTraits(.isHeader)
                            .fixedSize()
                        Spacer(minLength: 0)
                        UpdatesCourseFilter(courses: courses, courseID: courseID) { selection in
                            let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
                            NewHomeInput.animate(animation) {
                                courseID = selection
                                scroll.scrollTo("updates-top", anchor: .top)
                            }
                        }
                    }

                    if feed.status == .failed, feed.posts.isEmpty {
                        // Nothing to show: the same empty-state treatment and place as "No updates".
                        NewUIEmptyState(icon: Symbol.announcements, title: failureText, titleSize: .content) {
                            NewUIEmptyAction(title: "Retry", action: retry)
                                .disabled(retrying)
                                .accessibilityIdentifier("updates.retry")
                        }
                        .padding(.top, 60)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("updates.failed")
                    } else if feed.status == .failed {
                        VStack(spacing: Space.s12) {
                            status(failureText)
                            NewUIEmptyAction(title: "Retry", action: retry)
                                .disabled(retrying)
                                .accessibilityIdentifier("updates.retry")
                        }
                        .padding(.top, 4)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("updates.failed")
                    } else if feed.posts.isEmpty {
                        if feed.status == .loading {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("Loading updates")
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                        } else {
                            NewUIEmptyState(icon: Symbol.announcements, title: "No updates", titleSize: .content) {}
                                .padding(.top, 60)
                                .accessibilityIdentifier("updates.empty")
                        }
                    }

                    // Overlaid, so the outgoing and incoming feeds crossfade in place instead of stacking.
                    ZStack(alignment: .top) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(feed.posts) { post in
                                UpdatesPostView(post: post, initials: initials[post.course.id], now: now, calendar: calendar, loader: loader)
                                if post.id != feed.posts.last?.id {
                                    Rectangle()
                                        .fill(tokens.hairline)
                                        .frame(height: 0.5)
                                        .padding(.leading, 32 + Space.s12)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .id(courseID)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: 632)
                .padding(.horizontal, Space.pageEdge)
                .padding(.top, Space.s24)
                .padding(.bottom, 64)
                .frame(maxWidth: .infinity)
                .id("updates-top")
            }
        }
        .background(tokens.canvas)
        .foregroundStyle(tokens.text)
        .tint(tokens.text)
    }

    private func status(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(NewUITokens.font(.content))
            .foregroundStyle(tokens.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

private struct UpdatesPostView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var parsed: (key: String, blocks: [RichBlock])?
    let post: UpdatesFeed.Post
    let initials: SidebarCourseInitials?
    let now: Date?
    let calendar: Calendar
    let loader: UpdatesFeedLoader

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    var body: some View {
        let html = post.bulletin.text ?? ""
        let key = RichTextCache.key(for: html)
        let blocks = (parsed?.key == key ? parsed?.blocks : RichTextCache.cachedBlocks(key: key)) ?? []
        let (heading, remaining) = extractHeading(blocks)
        HStack(alignment: .top, spacing: Space.s12) {
            UpdatesCourseBadge(course: post.course, initials: initials, size: 32)
                .help(post.course.displayTitle)
            VStack(alignment: .leading, spacing: Space.s8) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                        Text(heading ?? post.course.shortTitle)
                            .font(NewUITokens.font(.content, .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        if post.bulletin.pinned == true {
                            Image(systemName: Symbol.pinFilled)
                                .font(.system(size: GlyphSize.micro))
                                .foregroundStyle(tokens.courseColors(for: post.course.id).hue)
                                .accessibilityLabel("Pinned")
                        }
                        Spacer(minLength: 0)
                        if let date = post.bulletin.published {
                            UpdatesPostTimestamp(date: date, fixedNow: now, calendar: calendar)
                                .foregroundStyle(tokens.muted)
                        }
                    }
                    let byline = [post.bulletin.publishedBy?.fullName?.nonEmpty,
                                  heading == nil ? nil : post.course.shortTitle]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !byline.isEmpty {
                        Text(byline)
                            .font(NewUITokens.font(.secondary))
                            .foregroundStyle(tokens.muted)
                    }
                }
                let body = remaining + post.bulletin.media(after: remaining)
                if !body.isEmpty {
                    RichTextView(blocks: body, tone: .updates, courseID: post.course.id)
                        .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                }
                if (post.bulletin.resourcesCount ?? 0) > 0 {
                    UpdatesPostAttachments(bulletinID: post.bulletin.id, courseID: post.course.id,
                                           count: post.bulletin.resourcesCount ?? 0, feed: loader)
                }
            }
        }
        .padding(.vertical, Space.s8)
        .accessibilityElement(children: .contain)
        .task(id: key) {
            let blocks = await RichTextCache.loadBlocks(html, key: key)
            guard !Task.isCancelled else { return }
            parsed = (key, blocks)
        }
    }

    // Bulletins have no title field. A simple opening heading can sit above the author's name.
    // Styled headings and headings with links stay in the rich body.
    private func extractHeading(_ blocks: [RichBlock]) -> (String?, [RichBlock]) {
        guard case .heading(_, let runs) = blocks.first,
              runs.allSatisfy({ $0 == RichRun(text: $0.text) }),
              let title = runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        else { return (nil, blocks) }
        return (title, Array(blocks.dropFirst()))
    }
}

extension Bulletin {
    /// The pictures and the embedded page posted with the text, but not in it.
    func media(after blocks: [RichBlock]) -> [RichBlock] {
        let sources = Set(blocks.flatMap { block -> [String] in
            switch block {
            case .image(let source, _), .embed(let source): [source]
            case .paragraph(let runs): runs.compactMap(\.imageSource)
            default: []
            }
        })
        var seen = sources
        var media: [RichBlock] = []
        for image in attachedImages ?? [] {
            let urls = [image.previewFileUrl?.nonEmpty, image.originalFileUrl?.nonEmpty].compactMap { $0 }
            if let source = urls.first, seen.isDisjoint(with: urls) {
                media.append(.image(source: source, alt: nil))
            }
            seen.formUnion(urls)
        }
        if let source = embedUrl?.nonEmpty, !seen.contains(source) {
            media.append(.embed(source: source))
        }
        return media
    }
}

/// Only the timestamp ticks every minute, so posts and rich text do not re-render on the clock.
struct UpdatesPostTimestamp: View {
    let date: Date
    var fixedNow: Date? = nil
    let calendar: Calendar

    var body: some View {
        Group {
            if let fixedNow {
                label(now: fixedNow)
            } else {
                TimelineView(.everyMinute) { context in
                    label(now: context.date)
                }
            }
        }
        .font(NewUITokens.font(.secondary))
        .monospacedDigit()
        .fixedSize()
        .help(date.formatted(
            Date.FormatStyle(date: .complete, time: .shortened, locale: calendar.locale ?? .current,
                             calendar: calendar, timeZone: calendar.timeZone)
        ))
    }

    private func label(now: Date) -> some View {
        Text(UpdatesFeedTime.label(for: date, now: now, calendar: calendar))
    }
}

/// A post's files, read when it shows them.
struct UpdatesPostAttachments: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var openedFileID: String?
    @State private var hoveredFileID: String?
    @FocusState private var focusedFileID: String?
    let bulletinID: Int
    let courseID: Int
    /// How many the post says it has.
    let count: Int
    let feed: UpdatesFeedLoader

    private var loader: CollectionLoader<BulletinElement> { feed.attachments(for: bulletinID) }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(loader.records) { file in
                let resource = file.courseResource(courseId: courseID)
                let title = resource.title
                let hovered = hoveredFileID == resource.id
                HStack(spacing: 0) {
                    NewHomeButton(keyboardFocused: focusedFileID == resource.id,
                                  itemFocus: ($focusedFileID, resource.id), hoverFill: .clear) {
                        openedFileID = resource.id
                        navigation.openFilesRow(resource, courseId: courseID)
                    } label: {
                        HStack(spacing: Space.s6) {
                            Image(systemName: Symbol.file(fileName: title))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(tokens.fileKindColor(fileName: title))
                                .accessibilityHidden(true)
                            // The name without its extension, as in Plans and Resources; the icon gives the kind.
                            Text(NewCourseRailPreview.fileName(title))
                            if model.localFileURL(for: resource.id) != nil {
                                Image(systemName: Symbol.saved)
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(tokens.muted)
                                    .accessibilityLabel("Saved")
                            }
                        }
                        .font(NewUITokens.font(.body))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .padding(.horizontal, Space.s6)
                        .frame(minHeight: Size.control, alignment: .leading)
                    }
                    .contextMenu { NewFileSaveActions.MenuItems(resource: resource, separated: false) }
                    .disabled(model.downloadStates[resource.id] == .downloading)
                    NewFileSaveActions(resource: resource, showsHoverActions: hoveredFileID == resource.id)
                }
                .background(hovered ? NewUITokens(scheme: scheme).hover : .clear,
                            in: RoundedRectangle(cornerRadius: Radius.m))
                .highlightOnHover { over in
                    if over { hoveredFileID = resource.id }
                    else if hoveredFileID == resource.id { hoveredFileID = nil }
                }
                .padding(.leading, -Space.s6)
                if case .failed(let reason) = model.downloadStates[resource.id] {
                    ErrorLine(reason)
                }
            }
            if case .failed = loader.state.phase {
                HStack(spacing: 8) {
                    Text("Attachments couldn’t be loaded")
                        .font(NewUITokens.font(.secondary))
                        .foregroundStyle(tokens.muted)
                    NewUIEmptyAction(title: "Retry", small: true) {
                        Task { await feed.retryAttachments(for: bulletinID, using: model) }
                    }
                }
            }
        }
        .task { await feed.loadAttachments(for: bulletinID, using: model) }
        // The teacher added or removed one while the post was open.
        .onChange(of: count) { Task { await feed.retryAttachments(for: bulletinID, using: model) } }
        .onChange(of: model.viewerItem?.id) { previous, current in
            if current == nil, let previous, previous == openedFileID {
                focusedFileID = previous
                openedFileID = nil
            }
        }
    }
}

private struct UpdatesCourseBadge: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    let course: Course
    /// The sidebar's letters for this course, so it reads the same in both places.
    let initials: SidebarCourseInitials?
    let size: CGFloat

    var body: some View {
        let tokens = model.newUITokens(scheme: scheme)
        Text(initials?.text ?? NewHomeNames.initials(course.shortTitle, locale: locale))
            .font(.system(size: size == 32 ? TypeScale.micro : 9, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .foregroundStyle(tokens.sidebarCourseBadgeInk(for: course.id))
            .frame(width: size, height: size)
            .background(tokens.courseColors(for: course.id).tint,
                        in: .rect(cornerRadius: size == 32 ? Radius.m : Radius.chip, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct UpdatesCourseFilter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var isOpen = false
    @State private var openedByKeyboard = false
    let courses: [Course]
    let courseID: Int?
    let select: (Int?) -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let course = courses.first { $0.id == courseID }
        let initials = SidebarCourseInitials.make(for: model.courses, locale: locale)
        let title = course?.shortTitle ?? String(localized: "All courses")
        NewHomeButton(selected: isOpen, keyboardFocused: focused, shaped: true, radius: Radius.m, action: toggle) {
            HStack(spacing: Space.s6) {
                if let course { UpdatesCourseBadge(course: course, initials: initials[course.id], size: 18) }
                Text(title)
                    .lineLimit(1)
                Image(systemName: Symbol.expand)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .font(.system(size: GlyphSize.micro, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .accessibilityHidden(true)
            }
            .font(NewUITokens.font(.control, .medium))
            .padding(.horizontal, Space.s8)
            .frame(height: Size.control)
        }
        // A flat fill like the Resources menus: it sits in the header, it doesn't float.
        .background(tokens.tint, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        .focused($focused)
        .accessibilityLabel("Filter updates by course")
        .accessibilityValue(title)
        .accessibilityIdentifier("updates.filter")
        .disabled(courses.isEmpty)
        .popover(isPresented: presentation, arrowEdge: .bottom) {
            UpdatesCourseOptions(courses: courses, courseID: courseID, focusOnAppear: openedByKeyboard) { selected in
                select(selected)
                dismiss(returnsFocus: !NewHomeInput.isPointer)
            }
            .onExitCommand { dismiss(returnsFocus: true) }
        }
    }

    private func toggle() {
        openedByKeyboard = !NewHomeInput.isPointer
        presentation.wrappedValue.toggle()
    }

    private var presentation: Binding<Bool> {
        Binding(get: { isOpen }, set: { open in
            let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
            NewHomeInput.animate(animation) { isOpen = open }
        })
    }

    private func dismiss(returnsFocus: Bool) {
        presentation.wrappedValue = false
        if returnsFocus { focused = true }
    }
}

struct UpdatesCourseOptions: View {
    private enum Choice: Hashable {
        case all, course(Int)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @FocusState private var focus: Choice?
    let courses: [Course]
    let courseID: Int?
    var focusOnAppear = false
    let select: (Int?) -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let choices = [.all] + courses.map { Choice.course($0.id) }
        let initials = SidebarCourseInitials.make(for: model.courses, locale: locale)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 1) {
                    row(nil, initials: nil, tokens: tokens).id(Choice.all)
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                    ForEach(courses) { row($0, initials: initials[$0.id], tokens: tokens).id(Choice.course($0.id)) }
                }
                .padding(5)
            }
            .onChange(of: focus) { _, choice in
                if let choice { scroll.scrollTo(choice) }
            }
        }
        .frame(width: 248, height: min(320, CGFloat(choices.count * 27 + 17)))
        .foregroundStyle(tokens.text)
        // The popover's own chrome is its edge.
        .newUIGlass(in: Rectangle(), liquid: false, edged: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show updates from")
        .onAppear { if focusOnAppear { focus = .all } }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            let index = focus.flatMap { choices.firstIndex(of: $0) } ?? -1
            let next = index + (direction == .down ? 1 : -1)
            focus = choices[min(max(0, next), choices.count - 1)]
        }
    }

    private func row(_ course: Course?, initials: SidebarCourseInitials?, tokens: NewUITokens) -> some View {
        let choice = course.map { Choice.course($0.id) } ?? .all
        let selected = course?.id == courseID
        return NewHomeButton(selected: selected, keyboardFocused: focus == choice, radius: 6, action: { select(course?.id) }) {
            HStack(spacing: 6) {
                Image(systemName: Symbol.checkmark)
                    .font(.system(size: 10, weight: .medium))
                    .opacity(selected ? 1 : 0)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                if let course {
                    UpdatesCourseBadge(course: course, initials: initials, size: 18)
                } else {
                    Color.clear.frame(width: 18, height: 18).accessibilityHidden(true)
                }
                Text(course?.shortTitle ?? String(localized: "All courses"))
                    .font(NewUITokens.font(.menu))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
        }
        .focused($focus, equals: choice)
    }
}
