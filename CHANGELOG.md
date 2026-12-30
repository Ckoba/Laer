# Changelog

Notable changes to Laer are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.16] - 2026-12-30

- Right-clicking a reading that is only text now offers Copy Reference and Search Library on macOS 15 too.

## [0.1.15] - 2026-12-29

- A calmer look for the whole app: a paler frame, lighter shadows and shorter motion.
- Plans is one column, with the readings first and the next lecture on a raised card.
- Closing the window no longer quits Laer. Click it in the Dock to come back.
- Right-click a reading that is only text to search for it in your school's library.
- The classic interface is gone. Everything you saved is still there.

Fixed a crash when resizing the window beside a highlighted PDF, messages that could be sent twice, and many smaller bugs.

## [0.1.14] - 2026-12-27

The new interface for everyone, search inside slides, and many small fixes.

### Added
- Search finds words inside saved PowerPoint and Word files, and opens the slide.
- Search says how many files it hasn't looked inside, and can download them.
- A task shows the answer you handed in.
- New interface: exam dates you add show in Calendar and What's due.
- Files you had open come back after you quit Laer.
- New interface: Save course is in a course's right-click menu.

### Changed
- The new interface is now the default. If you chose Classic, you keep it, and you can switch in Settings.
- Return sends a message, and Command-Return starts a new line.
- Choosing a highlight colour in the reader marks text as you drag, until you choose another tool.
- New interface: folders in Resources stay open when you come back.
- Plans returns to where you were when you come back to a course.
- Going back to Home keeps your place.
- New interface: Plans has no overview above the lectures in a narrow window.

### Fixed
- Undo after writing a note in a PDF no longer crashes Laer.
- Return in a message no longer erases the text.
- Finished tasks are no longer shown as overdue.
- Find in a PDF no longer covers the word it found, and always marks it.
- Dark PDF pages: coloured slide titles no longer have holes.
- New interface: folding a topic in Plans no longer leaves lectures in the wrong place, and searching starts at the first match.
- New interface: messages fit a narrow window, and one you just sent is in view.
- New interface: starring an old course no longer empties Home.
- New interface: week view shows every hour beside an open file.
- Control-Command-S brings the sidebar back.
- Dragging a file tab no longer moves the window.
- New interface: an exam date that couldn't be removed can be removed again.
- New interface: Plans scrolls smoothly in long courses.

### Security
- The part of Laer that installs updates has the latest security fixes.

## [0.1.10] - 2026-12-23

A Home for exam season, files that open where you stopped reading, and a calmer Plans.

### Added
- New interface: when no lectures are near, Home shows one course to study, with what to read next, old exams and your own exam dates.
- New interface: mark a lecture as done in Plans.
- Files open on the page you stopped on, and Go to Page jumps to any page.
- New interface: a new message you haven't sent is kept until you send it.

### Changed
- New interface: Plans marks your next lecture, and searching for a date finds that day's lecture.
- New interface: Month in Calendar works with the arrow keys.
- Back returns to the page you left after a jump inside a file.
- A new course's plans show sooner, and the files for your next lectures stay on your Mac when space runs low.
- The download is now always called Laer.dmg.

### Fixed
- Pins, folded topics and hidden resources belong to your account, not to everyone who uses the Mac.
- After you switch accounts, search no longer reuses online results from the account before.
- New interface: Plans shows lecture times in your Mac's time zone, like Home and Calendar.
- New interface: search in Messages finds accented letters typed without the accent.
- Zooming out in a PDF no longer shows blank blocks before the page is drawn.
- Zooming a PDF with a pinch is steady: the page no longer slides when you let go, and the scroll bar no longer flashes.
- A pinch in a PDF no longer stops while your fingers are still moving.
- New interface: zooming and scrolling in focus mode no longer stutter.
- Dark PDF pages turn sharp sooner after a zoom and stay sharp in a fast scroll, and small text is even when zoomed out.
- New interface: text no longer flickers as it scrolls under the title in focus mode.
- New interface: in focus mode, the text of a PDF no longer jumps when you finish zooming with a pinch.
- New interface: the button that ends focus mode shows and works on its whole face, not only its bottom edge.
- The pointer over a PDF is an arrow, or a text pointer over text. The hand shows only over links and form fields you can click.
- Saving a whole course carries on when one folder fails, and says when files are missing.

## [0.1.9] - 2026-12-20

Focus mode and dark pages in the reader, your own shortcuts, and a faster, steadier new interface.

### Added
- Focus mode in the reader, as in Preview.
- Dark PDF pages: Light, Dark or Match Appearance in the reader's ⋯ menu.
- Settings ▸ Keyboard to change shortcuts.
- A short welcome after the first sign-in, and a note about the new interface after updating.
- Search shows the matching passage in plans, updates, events and messages.

### Changed
- ⌘1–9 switches file tabs; course tabs move to ⌃⌘1–4.
- New interface: one type and spacing scale, a new course Calendar, and Plans with a docked lecture index and readings beside files.
- Home fits a narrow column beside the reader.
- The new interface follows Increase Contrast and Reduce Transparency.
- Faster launch, refresh and search.

### Fixed
- A list that fails to load says so and offers Retry instead of spinning.
- Overdue tasks are labelled, not only shown in red.
- Links in PDFs open only web and mail addresses.
- A pasted school address lists every institution on that host.

## [0.1.8] - 2026-12-09

An optional new interface, a new sign-in and Settings, and Intel Mac support.

### Added
- An optional new interface. Turn it on with "Use new UI" in Settings. The classic interface stays the default.
- Laer runs on Intel Macs. Lecture briefs need Apple Intelligence, so they stay unavailable there.

### Changed
- New sign-in and Settings.

### Removed
- Signing in through the itslearning website inside Laer.

### Fixed
- Unsent assignment and message drafts are kept until you discard them.
- Laer checks that an assignment is open before uploading.
- A write the server redirects is reported as unconfirmed, not as sent.
- Downloads recover after their links are renewed.
- Replacing a page's media plays the new clip.
- Assignment dates without a time zone use your profile's time zone.
- Choosing another lecture while one is opening no longer opens the earlier one.
- ⌘W closes the open tab, not Laer.
- A pasted school address with :443 is recognised again.

## [0.1.7] - 2026-12-03

Motion, a clearer Home and many fixes.

### Added
- Motion across the app: pages, the sidebar and Home edit mode animate, and respect Reduce Motion.
- Home's week strip shows all-day events, event details and the kind of event.
- Activities with an embedded video tool open straight in the site view, which can play the video full screen.
- Appearance setting (System, Light or Dark).

### Changed
- Clearer Home and course views, with a compact course tab bar and a raised plan header.
- Clicking a scheduled class opens its own plan, preferring the lecture's timed plan over broad date ranges.
- Links in course text, files and media open inside Laer instead of the browser where possible.
- Back restores the selected search result and query.
- Smoother Plans scrolling, sidebar toggling and Home redraws.

### Fixed
- Submitting could target the previously opened assignment after switching from a notification.
- A message could send without its attachment, and an assignment could accept uploads before it opened or after it closed.
- A write could be sent twice after a server redirect. Writes are now sent exactly once and say clearly when nothing was sent.
- Plan and deadline times now follow your itslearning profile's time zone, including daylight-saving changes and dates saved by earlier versions.
- A slow plan lookup no longer pulls the calendar back after you move to another week.
- Calendar, Messages and search keep their saved data when a refresh stops early.
- Opening a file could show an older saved copy or a converted PDF of a different file.
- Refreshing a page no longer keeps playing the previous video.
- Word previews no longer add a blank last page.
- Session cookies are only sent to the institution's own HTTPS hosts.

## [0.1.62] - 2026-11-26

Crash fixes.

- Signing in through the browser no longer quits Laer as the sign-in returns, which also left you signed out on the next launch.
- Opening a file from a course's plans no longer freezes the window.
- Office previews no longer quit Laer when the preview helper fails or disconnects.
- Guards against crashes from unusual server retry delays, extreme list numbering in course text, and damaged saved layout or sidebar settings.

## [0.1.6] - 2026-11-25

Bug fixes and polish.

- Browser sign-in through `ASWebAuthenticationSession` with PKCE, and an option to remove all local data on sign-out.
- Security and privacy hardening for local storage, downloads and Office previews.
- Fixes for plan timezones, Messages pagination, calendar errors, sign-out races and accessibility.
- Prefetching and on-device lecture briefs are now off by default with a quiet first-run card.
- Added MIT license, `PRIVACY.md` and `SECURITY.md`.

## [0.1.5] - 2026-11-22

### Added
- Course notifications open the relevant page in Laer. Links with a native destination open that item directly.
- Supported itslearning links in course text, Messages and readings open in Laer. Assignments opened from Home go straight to their details.
- Messages show attachments in Laer and load earlier messages as you scroll.

### Changed
- Course files open sooner. The reader shows the first PDF page while the file downloads, and Office previews as they convert.
- Smoother switching in the sidebar.

## [0.1.4] - 2026-11-19

### Added
- Arrange Home: remove, add back, move and resize sections.
- Two-finger swipe and back/forward history in the main window.
- A Settings window, now home to the search options.

### Changed
- Opening a class from the calendar or Home opens its plan.
- Search groups results by kind in tabs, groups pages from the same document, keeps results while you type, and shows announcement authors.
- Messages show sent messages on the right and keep a reply draft per conversation.
- Course text keeps its formatting and can be selected.
- Layout and spacing polish across Home, Calendar, courses, files and messages.

### Fixed
- Window buttons no longer jump when switching screens.

## [0.1.3] - 2026-11-18

### Changed
- Redesigned sidebar and search palette.
- Home shows upcoming classes, deadlines and course updates together.
- Plans can be browsed by topic. Calendar adds Day and School week views.
- One click on the reader divider expands a PDF, and another restores the split view.

## [0.1.2] - 2026-11-17

### Added
- In-app updates with Sparkle: one click downloads, installs and restarts. *Check for Updates…* is in the app menu.
- Institution search as you type, by name or short name.
- A new tab page in the file viewer (⌘T) with search, recent files and shortcuts.
- Slides open as PDF, with the original file and PowerPoint export still available.
- Page rotation in the pages panel.
- Opt-in lecture briefs, made on your Mac with Apple Intelligence.
- A menu bar icon with upcoming lectures.

[Unreleased]: https://github.com/Ckoba/Laer/compare/v0.1.15...HEAD
[0.1.16]: https://github.com/Ckoba/Laer/releases/tag/v0.1.16
[0.1.15]: https://github.com/Ckoba/Laer/releases/tag/v0.1.15
[0.1.14]: https://github.com/Ckoba/Laer/releases/tag/v0.1.14
[0.1.10]: https://github.com/Ckoba/Laer/releases/tag/v0.1.10
[0.1.9]: https://github.com/Ckoba/Laer/releases/tag/v0.1.9
[0.1.8]: https://github.com/Ckoba/Laer/releases/tag/v0.1.8
[0.1.7]: https://github.com/Ckoba/Laer/releases/tag/v0.1.7
[0.1.62]: https://github.com/Ckoba/Laer/releases/tag/v0.1.62
[0.1.6]: https://github.com/Ckoba/Laer/releases/tag/v0.1.6
[0.1.5]: https://github.com/Ckoba/Laer/releases/tag/v0.1.5
[0.1.4]: https://github.com/Ckoba/Laer/releases/tag/v0.1.4
[0.1.3]: https://github.com/Ckoba/Laer/releases/tag/v0.1.3
[0.1.2]: https://github.com/Ckoba/Laer/releases/tag/v0.1.2
