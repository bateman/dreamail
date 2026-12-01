# Analysis: a Google Calendar side panel in the client

Status: analysis, 1 December 2026. The four owner decisions in section 3 are
taken; everything marked [P] needs the owner's approval. No app code changes
with this document.

Legend used throughout:

- **[V]** verified: in the code of this repository (file named), or in an
  official Google page (URL named), read on 1 December 2026;
- **[A]** assumed: Gmail or Google Calendar behaviour from memory, not found
  in an official page today, or a consequence inferred and not tested;
- **[P]** proposal of this document.

Example addresses: `example.com` only.

## 1. Summary

1. **[V]** Today Calendar is availability, RSVP and "Add to Calendar" for
   invitations (scope B, DEC-042), behind the build switch
   `DREAMAIL_CALENDAR`, off in the shipped build. No event is stored; the
   client can list calendars and read, import and answer events, but cannot
   create, edit or delete them.
2. **[V]** **No new OAuth scope and no re-consent.** The grant DreaMail
   already asks for (`calendar.events`, `calendar.events.freebusy`,
   `calendar.calendarlist.readonly`, DEC-048) covers everything the panel
   needs: `calendarList.list` with colours, `colors.get`, and `events`
   read/write. An owner who unticked a scope at consent reconnects, as today.
3. **[P]** The panel lives **inside the window's last column, below the
   toolbar**, not beside the split view as Ask AI does. That keeps the
   toggle button at the window's top-right corner whether the panel is open
   or not, which the owner requires. Ask AI and Calendar are mutually
   exclusive, as Gmail's side panel shows one app at a time.
4. **[V]** `syncToken` cannot be combined with `timeMin`/`timeMax`, and push
   notifications need an HTTPS server DreaMail does not have. **[P]** So the
   panel polls a bounded window (today −7 to +30 days) per shown calendar and
   replaces that window in an encrypted cache. Simple, bounded, deletes for
   free. `syncToken` stays a later optimisation if quota ever demands it.
5. **[P]** Storing events locally is new: today's rule is "locally only
   invitation events, nothing stored" (wave 4 defaults, `CalendarStore`).
   Owner decision 3 (offline read-only) needs it. Proposed DEC with
   DEC-019's guarantees: cascade on account removal and disconnect,
   `secure_delete`, no search index, no AI, no MCP, no logs.
6. **[P]** Six PRs instead of four: the read-only panel is split into a
   network-free shell (layout, button, demo data) and the data part, and
   "this and following" moves to its own PR (the API has no operation for
   it; the client must split the series).

## 2. State of the code [V]

### 2.1 Calendar folder

| File | What it does today | What the panel reuses |
|---|---|---|
| `Calendar/CalendarFeatures.swift` | Build switch `DREAMAIL_CALENDAR` (Info.plist `DreaMailCalendar`); empty in `Config/Signing.xcconfig:47`, so off in `make install`/`make release` and in CI | Same switch. Off: no button, no panel, no shortcut, no request |
| `Calendar/CalendarAuthorization.swift` | `CalendarScope.recommended = [eventsFreeBusy, events, calendarListReadOnly]` plus `userinfo.email`; separate consent with its own refresh token (`calendarRefreshToken.<account>`); `CalendarGrant` reads the granted scopes (the user can untick some) and exposes `canReadAvailability`, `canReadEvents`, `canWriteEvents`, `canListCalendars` | All of it, unchanged |
| `Calendar/CalendarClient.swift` | `calendars()` (calendarList.list, decodes `id, summary, timeZone, primary, accessRole` only); `events(calendarId:in:)` (`singleEvents=true`, **4 pages at most**, truncates); `events(calendarId:iCalUID:)`; `hasEvent`; `importEvent`; `freeBusy`; `respond` (GET then PATCH of attendees with `If-Match`, `sendUpdates=all`); `setOwnResponseQuietly` (`sendUpdates=none`). Errors classified without response bodies; 429/403 rate limits honoured | Transport, token source, error mapping, `respond`. To add: colour fields, `colors.get`, insert/patch/delete, `fields=` lists, more pages |
| `Calendar/CalendarStore.swift` | Migration v61: `calendarGrant`, `calendarSource` (calendars chosen **for conflicts**, DEC-046). Cascade from `account`; `purgeOrphans`. Comment: "No event is stored" | Pattern for the new tables |
| `Calendar/CalendarIntegration.swift` | The only door for the UI: connect, disconnect, `calendarList`, `choose`, `check` (availability and the invitation's event), `answer`, add to calendar. Memory caches by account, rate-limit pause, a generation counter so work started before a disconnect does not write back. Logs nothing | The door for the panel too (new methods), same pause and generation rules |
| `Calendar/CalendarInvitePlan.swift` | `importBody`: description sanitised (control, bidi, invisible characters removed, 8,000 scalars, `& < >` escaped because Calendar reads descriptions as HTML), meeting-link extraction | The same sanitiser for "Create event" from a message |
| `UI/CalendarAccountSettings.swift` | Settings → Accounts: connect/disconnect, "Choose Calendars…" (for conflicts) | The panel's own calendar picker lives in the panel (section 9) |
| `UI/CalendarInviteCard.swift` | Availability, RSVP, "Add to Calendar" in the message | Must agree with the panel after an RSVP (section 13) |

Migrations: `origin/main` registers up to `v79`
(`Store/Database.swift`); the panel's tables take the next free number at
the time of PR 2.

### 2.2 Layout

- `UI/ContentView.swift`: four modes (`Support/MailLayout.swift`):
  `list`, `compactDetail`, `threePane`, `threadFocus`. Three panes below
  `threePaneMinimumWidth` = 1,080 pt become compact; default window
  1,200 pt.
- Three panes: `NavigationSplitView` with sidebar (min 200, ideal 240,
  max 400), list (min 420, ideal 560) and reading pane. `SplitDividerHolder`
  (PR #155, C-100) observes the `NSSplitView` and, only during a mouse drag
  of divider 0 or 1, raises the far column's holding priority to 600 so a
  drag changes only the two columns beside it. It finds the split as the
  first ancestor `NSSplitView` with three arranged subviews and ignores
  resizes without a left-mouse event (pane shown/hidden, window resize).
- `paneButtons` (reading pane toggle ⌥⌘0, focus ⌘↩, Ask AI ⌥⌘M) sit at the
  **start** of the reading pane's toolbar, followed by a flexible spacer;
  the conversation's actions follow at the end (`ThreadDetailToolbar`). With
  the list only, they sit at the list column's trailing end. The toolbar's
  placement history is fragile (comments at `ContentView.swift:383` and
  `:769`: items migrating between columns, lost focus, `.primaryAction`
  rejected).
- **Ask AI is the only right-hand panel today**: an `HStack` beside the whole
  mailbox layout, width `AskAILayout.panelWidth` = 32 % of the window,
  clamped 320–480 pt, hidden below a 900 pt window. Its width is subtracted
  before the layout mode is chosen (`MailLayout.modeWidth`), so opening it
  on a 1,200 pt window switches three panes to compact. Its width is not
  animated (WKWebView relayout cost); only the panel slides.

### 2.3 Tests and demo

- `Support/DemoSeed.swift`: fictional mailbox (`DREAMAIL_DEMO=1`), fixture
  database key, two demo accounts; no calendar data.
- CI builds with the Calendar switch empty: no UI test touches Calendar
  today. Unit tests: `CalendarFeaturesTests`, `CalendarIntegrationTests`,
  `CalendarInviteTests` (fake transport, no network).
- `RemoteImageFetchTests.swift:432` already scans a folder for forbidden
  logging calls (`NSLog`, `os_log`, `Logger(`, `print(`…): the same test
  applies to the Calendar folder.

## 3. Owner's decisions and their limitations

### 3.1 Multiple accounts

Decision: the unified view shows the shown calendars of all accounts with
Calendar connected, merged, each in its own colour; a single-account view
shows only that account's calendars.

Limitations [P] (to be stated in the panel's help text and in the DEC):

| Case | What happens | Why not more |
|---|---|---|
| Same meeting invited to two accounts | Two events, side by side, each in its calendar's colour | Different `id`s; they share the `iCalUID` [V events resource], but merging would hide which account answers. Not merged |
| Same calendar visible from two accounts (shared, subscribed) | Shown once, under the account with the higher `accessRole` (owner > writer > reader > freeBusyReader); tie → first account in the rail | Same `calendarId`, same events: a duplicate with no information |
| New event in the unified view | Goes to the calendar chosen in the quick-create picker; default: the primary calendar of the account of the conversation open in the reading pane, else of the first account in the rail. The picker groups writable calendars by account | Gmail has one account per tab and no such choice [A] |
| Colour clash between accounts | Possible: both primary calendars can have the same Google colour. Kept: the owner wants Google's colours. The popover names account and calendar; the user can change the colour in Google Calendar | Recolouring would break the requirement |
| Different time zones per account | Everything is drawn in one display zone (3.2) | |
| Account without Calendar connected, or with `calendarList` unticked | Skipped; the options show "Connect Google Calendar for …" (opens Settings) | |
| Rate limit on one account | That account's events stay as cached, with its own staleness note; the others refresh | Existing per-account pause |

### 3.2 Day view only

Decision: as Gmail's panel. Present [P]: "Today", previous/next day, date
picker (click on the date), all-day band, red current-time line, opens
scrolled to now (to 8:00 on another day [A]), time-zone label in the hour
gutter (e.g. "GMT+01").

Not present, by decision:

- no week, month or schedule views (the "Open in Google Calendar" link
  covers them);
- no visual spanning of multi-day events: a multi-day all-day event appears
  in the all-day band of each day it covers; a timed event crossing
  midnight is drawn clipped to the day, with its full times in the
  popover;
- no search of events.

Display zone [P]: the Mac's time zone, as every macOS calendar view does.
The user's Google Calendar zone setting needs `settings.get`, which needs
`calendar.settings.readonly` or wider [V
https://developers.google.com/calendar/api/v3/reference/settings/get]: not
in the grant. When the primary calendar's `timeZone` (already read) differs
from the Mac's, the gutter label shows both names in its tooltip.

### 3.3 Offline

Decision: offline, the panel shows the last downloaded events read-only;
edits only online.

Limitations [P]:

- **No queue for edits.** Create, edit, delete, drag, RSVP are disabled
  offline (buttons dimmed, tooltip "You're offline"). An edit that fails for
  lack of network is not retried: the panel says so and restores the event.
  Mail's Outbox is not reused.
- **Staleness.** The header shows "Updated 10:42" when the last refresh is
  older than two polling periods, and "Offline · events as of 10:42" offline.
  Per account in the unified view (the oldest one is shown, with details in
  its tooltip).
- **Cache window.** Today −7 to +30 days. Outside it, offline, the grid
  shows "Not available offline". Online, a day outside the window is
  fetched on navigation and kept in memory only.
- A change made in Google Calendar while offline shows up at the first
  refresh after reconnection; nothing is merged, the window is replaced.

### 3.4 Future: secondary time zone

Not in scope. Room left in the design [P]: the hour gutter is drawn from an
array of zones (today one element), its width computed from that array; the
current-time line and the all-day band do not depend on the gutter. Adding
a second zone is then a preference plus a second gutter column, without
touching layout or data. Google Calendar's own secondary-zone setting would
need `calendar.settings.readonly` (re-consent); a local preference would not.

## 4. Gmail reference

| Fact | Tag and source |
|---|---|
| Side panel opened from the bottom right ("Show side panel"), Calendar app: "Check your schedule and add or edit events." Hide: close the app, then "Hide side panel" | [V] https://support.google.com/mail/answer/106237 |
| Create from the panel: "Click a time on the calendar. Enter event details. Click Save." | [V] same page |
| No shortcut to open the panel. "Switch between the Calendar/Keep/Tasks sidebar and your inbox": ⌘/Ctrl + Alt + `,` and ⌘/Ctrl + Alt + `.` | [V] https://support.google.com/mail/answer/6594 |
| Panel shows a day view only, with Today, arrows and date; calendars shown are those selected in Google Calendar; no calendar picker inside the panel | [A] not in the help pages read |
| Calendar shortcuts: `t` today, `j`/`n` next range, `g` go to date, `d`/`1` day view, `c` create, `e` details, Backspace/Delete delete, `z` undo, `r` refresh | [V] https://support.google.com/calendar/answer/37034 |
| Recurring edit: "This event", "This and following events" (only from the second occurrence), "All events" | [V] https://support.google.com/calendar/answer/37115 |
| Same three choices on delete | [A] the page covers edit only |
| Guest notification prompt after create/edit/delete with guests: "Send" / "Don't send" | [A] the help page (answer/37033) returned 404 |
| Guest permissions: "Modify event", "Invite others", "See guest list"; Modify implies the other two | [V] https://support.google.com/calendar/answer/72143 |
| Event colour: chosen per event; "Nobody else can see the color you set for your events unless they have permission to make changes to your calendar." | [V] same page |
| RSVP: "Yes", "No", "Maybe" (and "Propose a new time", "Add note") | [V] https://support.google.com/calendar/answer/37135 |
| Create event from a message: "More" → "Create event"; "Copies the Gmail subject and message text" and "Adds the recipient on the Gmail message as an invitee"; opens a new browser tab | [V] https://support.google.com/calendar/answer/13469141 |
| Past events dimmed; declined events struck through (when "Show declined events" is on); not answered = outlined; Maybe = striped | [A] not in the pages read; to compare on C-119 |

## 5. Calendar API facts [V]

Sources: https://developers.google.com/calendar/api/v3/reference/events/list,
`/guides/sync`, `/guides/push`, `/guides/quota`, `/guides/errors`,
`/v3/reference/calendarList`, `/v3/reference/colors`,
`/v3/reference/events`, `/v3/reference/events/insert`,
`/v3/reference/events/update`, `/guides/recurringevents`,
`/guides/create-events`,
https://developers.google.com/workspace/calendar/api/concepts/inviting-attendees-to-events.

- **Sync tokens.** Not allowed with `syncToken`: `iCalUID`, `orderBy`,
  `privateExtendedProperty`, `q`, `sharedExtendedProperty`, `timeMin`,
  `timeMax`, `updatedMin` (400 otherwise). `nextSyncToken` only on the last
  page. Expired token: 410 (`fullSyncRequired`), wipe and full sync. The
  initial full sync "can optionally" be restricted (the guide's sample uses
  `timeMin`); `singleEvents=true` appears with `syncToken` in the guide.
  How far `singleEvents` expands an endless series is not documented.
- **Push.** The channel's address must be HTTPS with a valid certificate;
  channels expire and are not renewed automatically; "Notifications are not
  100% reliable." A desktop app has no such address [A, inference].
- **Quota.** 10,000 requests/minute per project, 600/minute per user per
  project, sliding window. 403 `userRateLimitExceeded`, 403/429
  `rateLimitExceeded`; truncated exponential backoff up to 32–64 s; vary
  schedules by ±25 %. `events.patch` costs three units. The quota page
  announces tier changes dated 24 November 2026 and 1 April 2027 (not read).
- **calendarList.** `backgroundColor`, `foregroundColor` (hex, they
  supersede `colorId`), `selected` ("Whether the calendar content shows up
  in the calendar UI", default false), `hidden` (returned only when true),
  `summaryOverride`, `accessRole` ∈ `freeBusyReader`, `reader`,
  `writerWithoutPrivateAccess`, `writer`, `owner`. `list` omits hidden
  calendars unless `showHidden=true`. `patch` needs `calendar`,
  `calendar.app.created` or `calendar.calendarlist`: no read-only scope.
- **colors.get.** Calendar and event palettes, `background` and `foreground`
  per key. Accepted scopes include `calendar.calendarlist.readonly` and
  `calendar.events.freebusy` (both granted today); `calendar.events` alone
  is **not** accepted.
- **Event.** `colorId` (event palette); `eventType` ∈ `default`,
  `birthday`, `focusTime`, `fromGmail` (cannot be created), `outOfOffice`,
  `workingLocation`, immutable; only `default` events can be moved to
  another calendar. `attendees[].responseStatus` ∈ `needsAction`,
  `declined`, `tentative`, `accepted`. `attendeesOmitted`. `guestsCanModify`
  (default false), `guestsCanSeeOtherGuests` (default true). `locked` blocks
  summary, description, location, start, end, recurrence. `privateCopy`.
  `organizer.self`. `hangoutLink`, `conferenceData.entryPoints`
  (`video`, `phone`, `sip`, `more`). `htmlLink`. `status: cancelled` = deleted
  (cancelled instances of a series are kept). `transparency`.
- **Writes.** `sendUpdates` ∈ `all`, `externalOnly`, `none` (the insert
  page's stated default is inconsistent; always send it explicitly).
  `conferenceDataVersion=1` with `conferenceData.createRequest`
  (`requestId`, `conferenceSolutionKey.type = hangoutsMeet`) creates a Meet
  link, asynchronously (`status.statusCode` pending/success/failure).
- **Recurrence.** Instances share the `iCalUID`, have their own `id` and an
  immutable `originalStartTime`. One instance: change or cancel the instance.
  "Do not modify instances individually" to change the whole series or
  "this and following"; the guide gives **no** procedure for "this and
  following".
- **Attendee's copy.** Private (per attendee): reminders, `colorId`,
  `transparency`, `extendedProperties.private`. Other changes stay on their
  copy and "might be lost if the organizer makes a change"; only
  `responseStatus` propagates. Guest permissions are organizer-only (403
  `forbiddenForNonOrganizer`).

## 6. OAuth scopes

Granted today (DEC-048, `CalendarScope.recommended`) [V]:
`calendar.events`, `calendar.events.freebusy`,
`calendar.calendarlist.readonly`, plus `userinfo.email`.

What the panel needs:

| Need | Call | Scope that serves it | Granted? |
|---|---|---|---|
| Calendars, colours, `selected`, `accessRole` | `calendarList.list` | `calendar.calendarlist.readonly` | Yes [V] |
| Palettes for `colorId` | `colors.get` | `calendar.calendarlist.readonly` or `calendar.events.freebusy` | Yes [V] |
| Read events | `events.list`, `events.get` | `calendar.events` | Yes [V] |
| Create, edit, delete, move, RSVP | `events.insert/patch/delete/move` | `calendar.events` | Yes [V] |
| Write back the "shown" choice to Google | `calendarList.patch` | `calendar.calendarlist` | **No**: not asked [P], the choice stays local (section 9) |
| User's Calendar time zone, default event length | `settings.get` | `calendar.settings.readonly` | **No**: not asked [P] (3.2, 10.2) |

So **no re-consent** [V for scopes; P for the choice not to ask more].
Incremental authorization is not supported for installed apps [V
https://developers.google.com/identity/protocols/oauth2/native-app], so any
new scope would mean a full second consent: one more reason to stay within
the grant.

Consent screen [V https://support.google.com/cloud/answer/13464321,
https://developers.google.com/identity/protocols/oauth2/production-readiness/sensitive-scope-verification]:
"reading events stored in Google Calendar" is a sensitive-scope example;
sensitive verification needs a use-case justification, an unlisted demo
video of the OAuth flow, a privacy policy and a verified domain, and takes
up to 10 days. No page read names a Calendar scope as restricted (the
restricted list, answer/9110914, was not read) [A: none is restricted].
The panel adds no scope, so it changes nothing here; but its use case
("show and edit the user's calendar beside mail") must be in the
justification if the project is ever verified. An unverified project in
"Testing" has a user cap and a limited refresh-token lifetime [V, numbers
not stated on the pages read; A: 100 users, 7 days].

## 7. Design: data

### 7.1 Sync [P]

Polling a bounded window, not `syncToken`:

- For each shown calendar: `events.list` with `singleEvents=true`,
  `timeMin` = today −7 days, `timeMax` = today +30 days (in the display
  zone), `maxResults=250`, a `fields=` list limited to what is drawn and
  shown in the popover. Up to 8 pages; past that the day shows
  "Too many events to show" for the cut part. The result **replaces** the
  calendar's window in the cache in one transaction: deletions need no
  tombstones.
- When: when the panel opens; every 5 minutes ±25 % while it is open and
  the app is active (Google's advice to vary schedules); on "Refresh"
  (`r` with focus in the panel, as Calendar); after any write, the edited
  calendar only. Nothing while the panel is closed, the app inactive, or
  the Mac offline. No background sync.
- Navigation outside the window: one fetch for that day, memory only.
- Quota: 10 shown calendars × one request per 5 minutes ≈ 2 requests a
  minute per user, against 600 [V]. The existing per-account rate-limit
  pause applies.
- Why not `syncToken`: it cannot carry `timeMin`/`timeMax`, its growth over
  an endless series is undocumented, a 410 means a full wipe anyway, and a
  window replace is a few requests. Kept as a later optimisation (section
  16) if real accounts show cost or latency.
- Why not push: needs a public HTTPS endpoint; DreaMail has no server
  (`docs/registro-decisioni.md`, local-first client).

### 7.2 Cache in the encrypted database [P]

New tables (next migration), all cascading from `account`, purged by
`CalendarStore.forget` and `purgeOrphans`:

- `calendarPanelCalendar`: per account and calendar, the panel's choice
  (`shown`), Google's `summary`/`summaryOverride`, `backgroundColor`,
  `foregroundColor`, `accessRole`, `timeZone`, `primary`, last successful refresh (for the staleness
  note). Rewritten from
  each `calendarList.list`; a calendar no longer listed goes, with its
  events.
- `calendarPanelEvent`: per account, calendar and event id: start, end,
  all-day, zone, title, location, description (plain text, capped as
  `importBody`'s 8,000 scalars), organizer, attendees (address, name,
  response; capped at 100), self response, `colorId`, `eventType`,
  `status`, `transparency`, `recurringEventId`, `originalStartTime`,
  `hangoutLink`/video entry point, `htmlLink`, `etag`, flags
  (`guestsCanModify`, `locked`, `privateCopy`, organizer is self).
- `colors.get` palettes: memory only, fetched once per launch per account.

Rules (from DEC-019): delete by `secure_delete` and WAL scrub as other
tables; disconnect and account removal leave nothing; events outside the
window are deleted at each refresh; the cache is never read by the search
index, AI context, MCP tools or notifications; nothing logged. This
replaces the wave-4 default "locally only invitation events" for the
panel's window only (proposed DEC-110).

## 8. Design: the panel

### 8.1 Placement and button [P]

- **Button**: the last item of the window's last column's toolbar, after
  the conversation's actions: the reading pane in three panes, the list
  column with the list only, the visible column in compact and focus. In
  every layout that is the window's top-right corner. Icon `calendar`,
  label and tooltip "Show Calendar (⌥⌘K)" / "Hide Calendar (⌥⌘K)",
  `accessibilityIdentifier("calendarPanelButton")`. Absent with the switch
  off. With the switch on but no account connected, the button is there and
  the panel says "Connect Google Calendar in Settings".
- **Panel**: inside that column, **below the toolbar**, on its trailing
  side (an `HStack` in the column's content: conversation | divider |
  panel). Because the column's own frame does not change, the button does
  not move when the panel opens or closes. Ask AI's way (beside the whole
  split view) would shrink the column and slide the button left by the
  panel's width: rejected for the owner's requirement.
- **Ask AI**: one or the other, as Gmail's side panel shows one app at a
  time [A]. Opening Calendar closes Ask AI and vice versa.

### 8.2 Widths, narrow windows, compact [P]

- Default 300 pt, min 260, max 480. Resizable by dragging its leading edge
  (a SwiftUI drag handle, not a nested `NSSplitView`: no interplay with
  `SplitDividerHolder`, which looks for the first ancestor split with three
  subviews and acts only on its own dividers [V]). Width persisted in
  `@AppStorage("calendarPanelWidth")`; open/closed in
  `@AppStorage("calendarPanelShown")`, like `readingPaneHidden`. The shown
  day is not persisted: it opens on today.
- Layout mode: the panel's width is subtracted before the mode is chosen,
  exactly as Ask AI's (`MailLayout.modeWidth`): three panes need
  1,080 pt + panel. On the default 1,200 pt window opening the panel goes
  to compact, as Ask AI already does. Accepted precedent; to confirm on
  C-118.
- With three panes, the reading pane column's minimum width becomes
  `readingMin (360) + panel width` while the panel is open
  (`navigationSplitViewColumnWidth(min:)`), so the split view takes the
  space from the list (to its 420 minimum) and the sidebar, not from the
  conversation. This changes a column constraint when the panel opens: it
  is a resize without a mouse drag, which `SplitDividerHolder` ignores [V];
  a UI test must prove the list|reading divider then still drags as in
  C-100 (two columns only).
- Window narrower than 900 pt (Ask AI's floor): the panel **overlays** the
  column's trailing side with a shadow instead of pushing, so the button
  still works. Gmail keeps pushing [A]; overlay is the price of a usable
  narrow window.
- Full-window conversations style (`fullWindowThreads`) and side-by-side
  compose: same rule, the panel attaches to whatever column is last.

### 8.3 Keyboard [P]

- Gmail has no shortcut to open the panel; ⌘/Ctrl+Alt+`,`/`.` move focus
  between the side panel and the inbox [V]. DreaMail: **⌥⌘K** toggles the
  panel (⌥⌘ is the family of ⌥⌘0 and ⌥⌘M; ⌥⌘C is macOS "Copy Style" in
  text views [A]); **⌥⌘.** and **⌥⌘,** move focus to the panel and back,
  as Gmail. ⌥⌘, must not shadow ⌘, (Settings): it has ⌥ [A: no clash, to
  test].
- Inside the panel only (focus there), Calendar's keys [V]: `t` today,
  `j`/`n` next day, `k`/`p` previous day [A: Calendar lists only next],
  `g` go to date, `c` create, `e` or Return details, Delete delete, `r`
  refresh, Esc closes the popover. These never fire while focus is in the
  list or the conversation, where DreaMail's single-key mail shortcuts
  live (`Support/KeyBindings.swift`).

## 9. Calendar picker and colours [P]

- In the panel's header, a "Calendars" menu (Gmail has none [A]; the owner
  asked for one): per account (in the unified view, one section per
  account), every calendar from `calendarList.list` with `showHidden=false`,
  a checkbox in the calendar's colour, its `summaryOverride` or `summary`.
- Default: Google's `selected` (what Google Calendar shows). The user's
  change is stored locally (`calendarPanelCalendar.shown`) and never
  written back (no `calendarList.patch`, no new scope). Limitation: a
  calendar ticked in Google Calendar later does not appear in DreaMail if
  the user unticked it here; a calendar new in Google follows its
  `selected`.
- Separate from DEC-046's conflict choice (`calendarSource`, primary by
  default): different purposes, different defaults. Open question 2.
- Colours [V fields; P use]: an event with `colorId` uses
  `colors.event[colorId]`; otherwise its calendar's `backgroundColor` and
  `foregroundColor`. Same values in light and dark mode. [A] The API's
  event palette may not match the hex Google Calendar web draws today
  (its newer named colours); C-119 compares side by side. If they differ, a
  fixed mapping from `colorId` to the web values is added (eleven entries),
  never an invented palette.
- Free/busy-only calendars (`freeBusyReader`), and every calendar of an
  account whose grant lacks `calendar.events` (`canReadEvents` false,
  `canReadAvailability` true): grey "Busy" blocks from `freeBusy`, no
  popover beyond the time, no edits.

## 10. Rendering and event details

### 10.1 The grid [P]

- Times by calendar arithmetic in the display zone, never 24 × 3,600 s: a
  DST day has 23 or 25 hours. All-day dates read with `CalendarSpan.from`
  (calendar zone, exclusive end) as the invitation code does.
- Hour rows 48 pt (scrollable), all-day band above (collapses past three
  rows with "+N more"), red line at now with a dot, refreshed every minute.
- Overlaps: events grouped into clusters of transitive overlap; each
  cluster laid out in columns, an event widened into free columns to its
  right (the usual calendar packing). Events shorter than 30 minutes drawn
  at 30-minute height with the title only.
- Past events (end before now): 60 % opacity [A Gmail].
- Self response: `declined` → title struck through, light fill, always
  shown (no option); `needsAction` → outlined (white fill, coloured
  border); `tentative` → striped fill [A]; `accepted` or organizer → solid.
- `transparency: transparent` events: same drawing (Calendar does not mark
  them) [A]. `workingLocation` events: not drawn in the grid, shown as a
  label in the all-day band. `outOfOffice`, `focusTime`, `birthday`: drawn,
  read-only.

### 10.2 Details popover [P]

Click (or Return) on an event: title; date and time with zone; recurrence
summary ("Weekly on Monday"); location (opens Maps only on click);
"Join with Google Meet" from `hangoutLink` or the `video` entry point, other
entry points listed (phone numbers as text); attendees with response icons
and counts ("3 yes, 1 awaiting"), organizer first, "Guest list hidden" when
`guestsCanSeeOtherGuests` is false and the user is not organizer;
description as **plain text** with `http(s)`/`mailto` links clickable (the
link's real address in the tooltip), never HTML rendered (descriptions are
sender-controlled); calendar name and account; RSVP "Yes / No / Maybe" for
an invited user; edit (pencil), delete (bin) and "Open in Google Calendar"
(`htmlLink`, in the default browser; [A] with several Google accounts in
the browser it may open the wrong one: `authuser=<account>` to be tested).

### 10.3 Quick create [P]

Click an empty slot: a 60-minute event at that time [A: Calendar's default
length, not readable without `calendar.settings.readonly`]; drag across
slots: that span (15-minute steps). The quick-create popover: title, date,
start/end, all-day, calendar (writable calendars only, grouped by account),
guests (address field with DreaMail's contact completion), "Add Google Meet
video conferencing" (off by default), "More options" opening the full
editor (location, description, guest permissions). Save: `events.insert`
with `conferenceDataVersion=1` and a `createRequest` when Meet is on. The
conference is created asynchronously [V]: while its status is `pending` the
popover says "Meet link pending" and the next refresh fills it; `failure`
says the event was saved without a Meet link.

Guest notification: with at least one guest, before saving, "Send
invitation emails to Google Calendar guests?" [Don't send] [Send]
(`sendUpdates=all` / `none`) [A labels]. Without guests: no prompt,
`sendUpdates=none`. `externalOnly` not offered.

### 10.4 Edit and delete [P]

| Event | Allowed in the panel |
|---|---|
| User is organizer, calendar `owner`/`writer` | Everything: fields, time, drag, delete, guests, Meet |
| Invited guest, `guestsCanModify` false | RSVP, own colour (private property [V]), remove from own calendar = delete with `sendUpdates=none` after "Remove this event from your calendar? The organizer is not notified." [A Gmail wording] |
| Invited guest, `guestsCanModify` true | As organizer, except guest permissions (organizer-only [V]) |
| `locked` or `privateCopy` | Colour and delete only |
| Calendar `reader` (holidays, subscribed, others' shared calendars) | Popover only, no edit, no drag, no delete |
| `writerWithoutPrivateAccess` | As writer; private events show "Busy" |
| `eventType` other than `default` | Popover; delete only for `focusTime`/`outOfOffice` the user created [A]; no move to another calendar [V] |

- Changing calendar: `events.move`, `default` events only [V].
- `sendUpdates`: with guests, every change of time, place, title,
  description or guests and every delete asks "Send update emails to
  Google Calendar guests?" / "Send cancellation emails…?" [Don't send]
  [Send]; colour and own response never ask.
- Concurrency: every patch and delete sends `If-Match: <etag>`; a 412
  reloads the event and says "This event changed in Google Calendar. Check
  it and try again."

### 10.5 Recurring events [P]

The dialog before save or delete: "This event", "This and following events"
(only from the second occurrence [V]), "All events".

- This event: patch or cancel the instance id.
- All events: patch the series (`recurringEventId`), keeping each instance's
  date and moving only the time of day when the time changed. Existing
  exceptions keep their overrides [A: Calendar behaviour].
- This and following: no API operation [V]. The client patches the series'
  `RRULE` with `UNTIL` just before the instance and inserts a new series
  from it with the changes. Consequences: a new event id and series, guests
  get a change and a new invitation, exceptions after the split are lost,
  RSVPs to the new series start again. Proposed as its own PR (PR 5) with
  these limits stated in the dialog's help.
- Delete "this and following": only the `UNTIL` patch.

### 10.6 Drag [P]

Drag the body to move (same day, 15-minute snap; to another day: not in a
day view), drag the bottom edge to resize. Only where 10.4 allows editing
the time. On drop: the recurrence dialog if recurring, then the guest
prompt if guests; optimistic move, restored on error. Not offered: all-day ↔
timed, multi-day resize.

## 11. "Create event" from a message [P]

- Where: the message's "More" menu (`ThreadDetailView`, next to "Show
  original" and "Filter messages like this"), as Gmail [V]. Opens the
  panel (if closed) and the full editor, prefilled; nothing is saved
  before "Save".
- Prefill, as Gmail [V]: title = subject (without `Re:`/`Fwd:` [A]),
  description = the message's text part (sanitised and capped as
  `CalendarInvitePlan.importBody`), guests = the message's recipients.
  Gmail says "the recipient" [V]; [P] From, To and Cc minus the user's own
  addresses, never Bcc. Time: the next full hour today [A]. Calendar: the
  message account's primary.
- Encrypted OpenPGP messages: description left empty, with "The message is
  encrypted: its text is not copied to Google Calendar." (decrypted text
  never leaves the device, `PGPRenderPolicy`, DEC-101 spirit).
- The invitation card's "Add to Calendar" stays as it is (DEC-102): it
  imports with the invitation's UID; "Create event" makes a new event with
  the user as organizer.

## 12. Privacy and security [P]

- Event data never reaches the AI context, Ask AI, MCP tools, the search
  index, notifications or logs. A unit test scans `Calendar/` and the panel
  views for logging calls (as `RemoteImageFetchTests.swift:432`). Changing
  this for AI or MCP needs an owner decision (open question 6).
- Errors keep today's rule: status and Google's reason token, never the
  body (`CalendarError.http`).
- Descriptions, locations and attendee names are sender-controlled
  (invitations): plain text only; links shown with their real address;
  Meet "Join" only for `https` and a `meet.google.com` host; other video
  links as plain links.
- Writes only on an explicit click; no automatic event creation beyond
  DEC-102's existing import.
- Cache under DEC-019 (7.2). Physical limits (SSD, backups) as in
  `SECURITY.md`.

## 13. Interaction with invitations

- RSVP in the panel uses `CalendarClient.respond` (calendar route, Google
  notifies the organizer once), the same path DEC-100 takes when the event
  is on the calendar: consistent, one notification.
- After an RSVP or "Add to Calendar" in a message, the panel refreshes the
  affected calendar; after an RSVP in the panel, `CalendarIntegration`'s
  in-memory locate cache for that `iCalUID` is dropped so the card shows the
  new answer.
- Recurring invitations: the card answers the whole series or e-mail only
  (DEC-100: single occurrences go by e-mail). The panel offers "This event /
  All events" for RSVP on a series instance [A Calendar]; "this event"
  patches the instance's attendee entry, which Google supports [A, to test
  on C-124].
- Disconnecting Calendar or removing an account empties the panel for that
  account immediately (generation counter, as today).

## 14. Accessibility and tests [P]

- VoiceOver: the grid is one container "Calendar, Monday 1 December";
  each event an element labelled "Title, 10:00 to 11:00, calendar Work,
  accepted, 3 guests", ordered by start; actions: "Show details", "Edit",
  "Delete", "Move 15 minutes later/earlier", "Make 15 minutes longer/
  shorter" (drag alternatives). Empty slots are not elements; the
  container's custom action "New event at…" opens quick create at the
  focused hour. Current time announced in the header ("Now 14:32").
  Colours never the only signal: response state also in the label.
- Demo fixture: `DemoSeed` gains two fictional calendars per demo account
  (`example.com` names), a palette, and a day of events covering overlaps,
  all-day, declined, tentative, needsAction, past, a recurring series, a
  read-only holiday calendar and a free/busy one. Served by a fake
  `CalendarTransport` when `DREAMAIL_DEMO=1`; never the network.
- CI: UI tests need the switch on. [P] the UI test job passes
  `DREAMAIL_CALENDAR=YES` on the `xcodebuild` line (the shipped build keeps
  the tracked empty value; `make install/release` unchanged). UI tests run
  only in CI, as today.
- Unit tests: overlap packing, colour resolution, window replacement,
  staleness text, permission table 10.4, recurrence split bodies, prefill
  from a message, the no-logging scan.

## 15. Risks

| Risk | Mitigation |
|---|---|
| Toolbar placement: the button must stay last and at the corner in every layout; history shows items migrating between columns and focus loss | UI test asserting the button's frame at the window's top-right in all four modes, panel open/closed, after divider drags and sidebar collapse; C-118 |
| Changing the reading pane's minimum width when the panel opens disturbs `SplitDividerHolder` (C-100) | Resize without mouse is ignored by design [V]; UI test of the divider drag with the panel open |
| 1,200 pt default window goes compact when the panel opens | Same as Ask AI today; owner confirms on C-118 (open question 4) |
| API palette ≠ Calendar web colours | C-119; mapping table only if needed |
| "This and following" splits a series | Own PR, help text, owner test C-123 |
| Events stored locally (personal data at rest) | Encrypted DB, bounded window, DEC-019 deletes; proposed DEC-110 |
| Duplicates and wrong-account creation in the unified view | Documented limits (3.1); account always named in the picker and popover |
| Testing-mode project: refresh tokens expire, user cap | Already true for scope B; state it to the owner |
| Quota tier changes from 24/11/2026 | Read the tier page before PR 2; polling is far below limits |
| Sender-controlled text (descriptions, links) | Plain text, visible link targets, `https` only for Join |

## 16. Out of scope

Week, month, schedule views; search; undo of edits and deletes; reminders and notifications;
secondary time zone (3.4); offline edit queue; `syncToken` and push;
tasks; room booking; "Propose a new time"; writing the calendar choice back
to Google; creating calendars.

## 17. Proposed decisions (for the registry)

To be recorded by the orchestrator; numbers are the next free ones on
`origin/main` today.

| DEC | Title | Content |
|---|---|---|
| DEC-109 | Calendar side panel: multiple accounts | Owner's decision 1 with the limits of 3.1: no merge of the same meeting across accounts; one calendar seen by two accounts shown once; new events default to the open conversation's account; Google colours kept even when they clash |
| DEC-110 | Calendar side panel: day view and offline cache | Owner's decisions 2 and 3: day view only; events of the shown calendars cached in the encrypted DB for today −7/+30 days, replaced at each refresh, deleted with the account or the Calendar connection; read-only offline, no edit queue; staleness note. Replaces "locally only invitation events" for this window |
| DEC-111 | Calendar side panel: placement | Button last in the last column's toolbar (window's top-right), panel inside that column under the toolbar; exclusive with Ask AI; width 260–480 (default 300), persisted; overlay below 900 pt; ⌥⌘K, ⌥⌘. / ⌥⌘, |
| DEC-112 | Calendar side panel: no new scope | Calendars shown chosen locally from Google's `selected`, never written back; display zone = the Mac's; default length 60 minutes. No `calendar.calendarlist` or `calendar.settings.readonly` |
| DEC-113 | Calendar side panel: data stays out of AI and MCP | Event data never reaches AI context, MCP tools, search index, notifications or logs |
| — | Future: secondary time zone | Owner's decision 4; local preference, gutter built as a list of zones (3.4) |

## 18. PR plan

Tiers as in `CLAUDE.md`. All behind `DREAMAIL_CALENDAR`.

| # | PR (branch) | Content | Tier | Size | Tests |
|---|---|---|---|---|---|
| 1 | `feature/calendar-panel-shell` | Button, panel placement inside the last column, width/handle/persistence, Ask AI exclusivity, narrow-window overlay, day grid with layout and overlap packing, demo calendars through a fake transport, CI UI job with the switch on. No network, no storage | Low risk | M | UI: button position in all modes, divider drag with panel open (C-100), widths; unit: packing |
| 2 | `feature/calendar-panel-readonly` | `calendarList` colours, `colors.get`, window polling, cache tables (migration), staleness, offline read-only, calendar picker, unified/single view, popover (read-only parts), "Open in Google Calendar", no-logging test | Standard (network, storage) | L | Fake transport: window replace, account removal/disconnect purge, 410/429, picker defaults; UI with demo data |
| 3 | `feature/calendar-panel-edit` | Quick create, full editor, Meet, guest prompt and `sendUpdates`, edit/delete single events, permission table, `If-Match`/412, undo, `events.move` | Standard (network, deletion) | L | Request bodies per case; no write offline; read-only calendars refuse |
| 4 | `feature/calendar-panel-rsvp-drag` | RSVP in the popover (shared with the invite card), drag move/resize, recurrence "This event / All events" for edit, delete, RSVP | Standard | M | Instance vs series bodies; card ↔ panel agreement |
| 5 | `feature/calendar-panel-recurrence-split` | "This and following" (UNTIL patch + new series), with its limits | Standard | M | Split bodies, first occurrence hides the option |
| 6 | `feature/calendar-create-from-message` | "Create event" in the message's More menu, prefill, encrypted-message rule | Standard (sends mail text to Google) | S | Prefill from fixtures; Bcc never; PGP empty description |

Changed from the expected shape: PR 1 of the request is split into 1 and 2
(network-free shell first, lowest-risk review of the layout, which is the
riskiest part for C-100); recurrence "this and following" is split from
drag and RSVP because it is the only part without API support.

## 19. Manual checks (proposed C-ids)

Next free after C-117 on `origin/main` and every remote branch (checked
1 December 2026).

- **C-118** Layout: the Calendar button stays at the window's top-right
  with the panel open and closed, in three panes, list only, compact,
  focus, side-by-side compose; dragging both dividers with the panel open
  changes only the two columns beside each (C-100); panel width drag,
  persisted across relaunch; open state persisted; below 900 pt the panel
  overlays; Ask AI and Calendar close each other; ⌥⌘K, ⌥⌘., ⌥⌘,.
- **C-119** Rendering against Google Calendar web, same day side by side:
  calendar colours and event `colorId` colours, light and dark; declined,
  tentative, not answered, past; overlaps; all-day band; red line; zone
  label; free/busy and holiday calendars.
- **C-120** Two accounts: unified view merges, single-account view filters;
  same meeting in both accounts shows twice; a calendar shared between the
  two shows once; new event defaults to the open conversation's account.
- **C-121** Offline: turn Wi-Fi off; cached days show, staleness note,
  edits disabled, a day outside the window says "Not available offline";
  disconnect Calendar and remove an account: the panel and its cache empty.
- **C-122** Create, edit, delete with and without guests: the prompt, a
  guest receives or does not receive mail accordingly; Meet link created
  and joinable; move to another calendar; changes visible in Google
  Calendar web; an edit made meanwhile in Google gives the 412 message.
- **C-123** Recurring: this / this and following / all for edit, delete and
  drag; guest without modify rights; holiday calendar read-only; split
  series as described.
- **C-124** RSVP from the panel: the organizer gets one notification; the
  invitation card in the message shows the same answer; RSVP to one
  instance of a series.
- **C-125** "Create event" from a message: title, description, guests (no
  Bcc), encrypted message leaves the description empty.
- **C-126** VoiceOver: navigate events, hear time, calendar and response;
  create via the custom action; move an event by 15 minutes.

## 20. Open questions for the owner

1. Approve the six-PR order, with the network-free shell first.
2. Calendar choice: keep the panel's choice separate from the conflicts
   choice (DEC-046), as proposed, or one shared choice?
3. Cache window today −7 / +30 days: enough offline?
4. Opening the panel on the default 1,200 pt window switches to compact (as
   Ask AI does). Acceptable, or should the panel overlay there?
5. Narrow windows: overlay below 900 pt (proposed) or hide the panel as Ask
   AI does?
6. Should event data ever reach Ask AI or MCP (e.g. "am I free on
   Thursday")? Proposed: no, until decided.
7. Guests for "Create event": Gmail's "the recipient", or From + To + Cc as
   proposed?
8. Shortcut ⌥⌘K, or another?
