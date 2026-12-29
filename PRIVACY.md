# Privacy

Laer has no server, no account of its own, no analytics, no telemetry and no crash reporting. Course data stays on your Mac. This page lists every destination Laer contacts and everything it stores.

## Network destinations

| Destination | When | What is sent |
| --- | --- | --- |
| `www.itslearning.com` | Choosing an institution | Your search text, sent to itslearning's public, unauthenticated site lookup. |
| Your institution's `*.itslearning.com` site | Sign-in, token refresh and every screen | OAuth authorization and token requests, then API requests with your access token in the `Authorization` header. Inline images in native course and message text use the institution's session cookies or an access token in a header. Cross-origin images in this text open only when you click their link. |
| Your institution's exact HTTPS origin | Opening a signed-in material view in Laer | The material URL or itslearning's signed entry URL, and applicable website-session cookies for the page and its resources. |
| Your institution's identity provider | Sign-in | Whatever its login page asks for. Browser sign-in opens a system browser sheet (`ASWebAuthenticationSession`). |
| `resource.itslearning.com` and the download hosts it redirects to | Opening or saving a file | The request itslearning signs for that file. Redirects stay on HTTPS. |
| `resource.itslearning.com` | Showing an image or media asset inside the signed-in material view | The asset URL, applicable website-session cookies, and WebKit request metadata such as the referrer. |
| `cdn.itslearning.com` | Showing the signed-in material view | Requests for itslearning's stylesheets, fonts and interface images, with WebKit request metadata such as the referrer. |
| `platform.itslearning.com` and your institution's Kaltura video tool (`*.kaf.itslearning.com`) | Opening an activity whose video is a Kaltura tool in the signed-in material view | Inside the page's video frame: the launch itslearning signs for you (your name, user and course details as itslearning sends them to the tool), applicable cookies for these hosts, and the tool's own requests. The tool's frame, and only that frame, may then load anything over HTTPS on port 443 from any host it chooses, plus `blob:` data it creates. Laer cannot list these hosts in advance: they are your institution's Kaltura deployment (player, media, playback analytics) and whatever else the tool's page embeds, such as Kaltura's font host or your institution's logo. |
| YouTube (`www.youtube.com`, `www.youtube-nocookie.com`), Vimeo (`player.vimeo.com`), Panopto (`*.hosted.panopto.com`), Kaltura (`cdnapisec.kaltura.com`, `player.kaltura.com`), and Microsoft Stream (`web.microsoftstream.com`, `*.sharepoint.com`) | Choosing to play an embedded video | The provider's embed URL with its video identifier and any embed parameters, your IP address and browser metadata. The player starts with a fresh, in-memory session and uses Laer's app identifier as the initial referrer. The provider can contact its media delivery and other service hosts during playback. |
| External HTTPS image hosts | Showing a profile picture hosted outside itslearning | A plain `GET` with no cookies, tokens or other credentials. These pictures are kept in memory only. |
| An exam-plan address you enter | Only if you add one on Home | A request for that URL, to show the PDF. |
| `github.com/Ckoba/Laer` releases (and GitHub's release-asset download hosts) | At launch, every six hours, and when you choose *Check for Updates…* | A request for `appcast.xml`. If you install an update, also the disk image (GitHub redirects release downloads to its asset CDN, such as `objects.githubusercontent.com` or `release-assets.githubusercontent.com`). Sparkle's system profile is turned off. |
| Links you open | When you open them | Opened in your default browser or the in-app viewer, at your request. |
| Your school's library, or one whose address you add in Settings | When you choose *Search Library* on a reading | Your default browser opens the library's search page, with the author and title in the address. Laer itself sends nothing. |

macOS may contact Apple's services on its own, for example to check Laer's notarization ticket. Laer does not call them directly.

The signed-in material view allows network loads only over HTTPS on port 443 to your institution's exact host, plus images and media from `resource.itslearning.com` and stylesheets, fonts and images from `cdn.itslearning.com`. A frame inside the page may launch a Kaltura video tool through `platform.itslearning.com` into `*.kaf.itslearning.com`; only that tool's frame may also load from any other HTTPS host on port 443, and from `blob:` data it creates. Video providers open in a separate WebKit session with their own temporary cookies.

On-device features (lecture briefs, text recognition in search) use Apple's local frameworks and make no network requests.

## Stored on your Mac

Everything below lives in Laer's sandbox container (`~/Library/Containers/app.laer.Laer`) unless noted otherwise.

| Data | Where | Notes |
| --- | --- | --- |
| OAuth access and refresh tokens | Keychain | One item per institution. Never written to files or logs. |
| Website session | In-memory WebKit data, separate from Safari. Nothing from it is saved. | Used for file access after OAuth sign-in. Sign-out also removes institution cookies that an earlier Laer saved to the Keychain. |
| Course data snapshots | JSON files under Application Support, per account | Courses, updates, plans, tasks, messages and resources, so Laer works offline. A failed refresh never replaces them. |
| Search index | `search.sqlite` (SQLite FTS5), per account | Titles and text of cached items and of saved PDF and text files. Text recognized from scanned PDFs and images with Apple Vision is added only if you turn on text recognition in Settings. |
| Saved files | `Downloads` under Application Support, per account | Removed only when you ask. |
| Files fetched before you open them | `Downloads` under Application Support, per account | Off by default. Only used if you turn on *Get files early*. Laer evicts these files once they pass 300 MiB. Opening or saving a file keeps it for offline use. |
| Reading history and exam dates | `study.json` under Application Support, per account | What you opened, the page you stopped on and the exam dates you set. Home uses it to suggest what to read next. |
| Unsent messages and answers | `message-drafts.json`, `reply-files.json`, `new-message.json`, `unfinished-sends.json` and `assignment-drafts.json` under Application Support, per account | Replies, a new message and answers to assignments you have not sent: text, recipients, the names of attached files and which messages were being sent when Laer quit. |
| Open and recent files | `open-tabs.json` and `recent-files.json` under Application Support, per account | The files you have open and the last ten you opened. Signing out removes both. |
| Study links and exam-plan address | `school-links.json` under Application Support, per account | Only if you added them. |
| Colours | `people-colors.json` and `course-colors.json` under Application Support, per account | The colour each person and course has in Laer. People are kept as a number made from their name, not the name itself. |
| Lecture briefs | Under Application Support, per account | Only if you agree when asked. Made on your Mac with Apple Intelligence from readings you saved. |
| Exam-plan PDF | Under Application Support, per account | Only if you add an exam-plan address. |
| Derived viewer caches | Caches (`Caches/`) and `URLCache` | Office files converted to PDF, named temporary copies used to open or export files (`NamedFiles`), inline images from verified accounts (`CourseImages`), and cached HTTP responses for the exam-plan URL. |
| Material viewer rules | WebKit content-rule cache | The institution host and rules for which resources the signed-in material viewer can load. |
| Course audio and video played in Laer | Container `tmp/LaerPlayback` | Temporary downloads cleared when playback closes, at the next launch, and when you remove all local data. |
| Preferences and UI metadata | `UserDefaults` | Chosen institution, the signed-in `Person`'s cached display name and profile image URL, the library search address you add, pinned and done lectures, folded topics, hidden resources, pages you rotated, appearance, layout and feature switches. |
| Exported files | Wherever you choose | Outside Laer's control once written. |

## Removing data

- **Sign Out (Keep Offline Files)** deletes saved credentials, the website session, the lists of open and recent files and derived viewer caches. Your offline files stay. Copies you changed in another app stay too: they move from `NamedFiles` to `EditedCopies` in your account's folder under Application Support.
- **Sign Out and Remove All Local Data** (in Settings and the app menu) also deletes snapshots, `search.sqlite`, saved and prefetched files, copies you changed in another app, reading history and exam dates, unsent messages and answers, lecture briefs, the exam-plan PDF and its address, study links, colours, the library search address you added, pinned and done lectures, folded topics, hidden resources and rotated pages in `UserDefaults`, `URLCache`, and temporary `LaerOffice-*` and `LaerPlayback` folders (plus any `LaerEphemeral-*` folder an earlier version left behind), for every account on this Mac.
- **Browser sign-in session.** Browser sign-in (`ASWebAuthenticationSession`) uses your default browser's cookie session so saved passwords and passkeys work. Signing out of Laer does not sign you out of your institution's identity provider in that browser. On a shared Mac, sign out in your browser as well.
- Deleting `~/Library/Containers/app.laer.Laer` after quitting Laer removes everything except the Keychain items. You can remove those in Keychain Access by searching for `app.laer.Laer`.

## Your institution

As with any client, including the website, your institution and itslearning can see how you use their service. Their privacy policies apply to that data.
