# Analysis: a Google Calendar side panel in the client

Status: analysis, 1 December 2026. The owner's four decisions (section 3)
and the answers to the open questions (section 20, same day) are taken;
DEC-109 to DEC-113 are final (section 17). [P] marks what this document
designed, now approved unless section 20 says otherwise. No app code changes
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
   exclusive, as Gmail's side panel shows one app at a time. **Owner's
   rule**: opening the panel never changes the layout mode and never
   touches the sidebar; its width comes from the list and the reading pane
   in proportion, and goes back to them on close (8.2).
4. **[V]** `syncToken` cannot be combined with `timeMin`/`timeMax`, and push
   notifications need an HTTPS server DreaMail does not have. **[P]** So the
   panel polls a bounded window (today −7 to +30 days) per shown calendar and
   replaces that window in an encrypted cache. Simple, bounded, deletes for
   free. `syncToken` stays a later optimisation if quota ever demands it.
5. **[P]** Storing events locally is new: today's rule is "locally only
   invitation events, nothing stored" (wave 4 defaults, `CalendarStore`).
   Owner decision 3 (offline read-only) needs it. DEC-110, with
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
- The panel's own writes win over a refresh for 2 minutes (memory only, at
  most 200, dropped on disconnect): a read that began before a create,
  edit, move or delete, or a list Google has not updated yet, neither
  brings back an event deleted or moved away (the move's source included,
  a whole series for "All events") nor removes or rolls back one created,
  changed or moved in. A read carrying another version than the ones
  before the write (another ETag) is Google's newer state and wins.
  Afterwards Google's list is the truth again.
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
- As built (PR 1): the button is not a toolbar item but a title-bar
  accessory at the window's trailing end (`CalendarTitlebarButton`), after
  every column's toolbar items. In a column's toolbar it went into the
  overflow menu when the reading pane was narrow (CI, 210 pt), and the
  extra item raised the column's minimum width, which squeezed the sidebar
  to its minimum at launch. ⌥⌘K is the View menu's "Show Calendar".
- Look (PR "calendar-panel-date-picker"): the accessory is still in the
  title bar, but drawn like the sidebar and reading-pane toolbar buttons of
  macOS 27: `.buttonStyle(.glass)` with a capsule shape, the symbol at the
  control's own size and weight (no fixed font or frame), the system's hover
  and pressed states. Like the sidebar and reading-pane buttons it does not change
  colour while the panel is open; the "on" state is the accessibility value
  "on" / "off" and the selected trait only. A toolbar item would match for free but is excluded: it
  broke the split dividers (#182, `SplitDividerUITests`). The UI test
  `CalendarPanelDatePickerUITests` attaches the top 60 pt of the window, kept
  always, with the three buttons side by side (closed and open), to compare
  them in the CI artifacts.
- **Panel**: inside that column, **below the toolbar**, on its trailing
  side (an `HStack` in the column's content: conversation | divider |
  panel). Because the column's own frame does not change, the button does
  not move when the panel opens or closes. Ask AI's way (beside the whole
  split view) would shrink the column and slide the button left by the
  panel's width: rejected for the owner's requirement.
- **Ask AI**: one or the other, as Gmail's side panel shows one app at a
  time [A]. Opening Calendar closes Ask AI and vice versa.

### 8.2 Widths: where the panel's width comes from [P, owner's rule]

Owner's rule (answer to question 4): opening the panel **never changes the
layout mode** the user is in (no switch to compact) and **never changes the
sidebar's width**. The panel takes its width from the list (second column)
and the reading pane (third column); closing it gives the width back to
them in the same proportion.

- **Panel width**: default 300 pt, min 260, max 480. Resizable by dragging
  its leading edge (a SwiftUI drag handle, not a nested `NSSplitView`: the
  holder looks for the first *ancestor* split with three subviews [V], so a
  split inside the column would not be confused with it, but a handle is
  less code). Width in `@AppStorage("calendarPanelWidth")`, open/closed in
  `@AppStorage("calendarPanelShown")`, like `readingPaneHidden`. The shown
  day is not persisted: it opens on today.
- **Layout mode**: unlike Ask AI, the panel's width is **not** subtracted in
  `MailLayout.modeWidth`; the mode depends on the window and the user's
  choices only, as if the panel were closed.

Three panes, opening (list width `L`, reading pane width `P`, both without
the panel; minimums `Lmin` = 420 [V `ContentView.swift`], `Pmin` = 360 [P];
`W` = the stored panel width):

1. Room: `R = (L − Lmin) + (P − Pmin)`.
2. `W ≤ R`: the panel opens at `W`. The list gives `W × L / (L + P)`, the
   reading pane the rest: both keep their proportion.
3. `260 ≤ R < W`: the panel opens at `R` (its widest that fits), the list
   and the pane each go to their minimum. The stored width is not changed.
4. `R < 260`: the panel **overlays** the reading pane's trailing side with
   a shadow, at `W` (or the column's width less 40 pt, if smaller); nothing
   is resized. Same overlay as below 900 pt.

How the width moves, with the C-100 holder (`SplitDividerHolder`, PR #155):

- The sidebar's width is the position of divider 0; it is never set. Only
  divider 1 (list | reading pane column) moves: to `S + L'`, where `S` is
  the sidebar's current width and `L' = L − W × L/(L+P)`. The panel lives
  inside the third column, so that column grows by `P' + W − P` and its
  conversation area shrinks to `P'`.
- `NSSplitView.setPosition(_:ofDividerAt: 1)` changes only the two views
  beside divider 1, so the sidebar is untouched by construction. The split
  view is reached the same way the holder does (an AppKit view inside the
  list column walking up to the three-column `NSSplitView`); the holder and
  this mover share that lookup instead of duplicating it.
- The holder acts only when the current event is a left-mouse *down* or
  *drag* on that window [V]. Opening comes from a button (*mouse up*) or
  ⌥⌘K (*key down*): the holder does not act, and no priority is raised.
  Its "settle divider 1 on the first drag" step also does not run, since
  this is not a drag; it runs on the user's next real drag as today.
- As built (PR 1): the third column's minimum is **not** raised while the
  panel is pushed. Changing a `NavigationSplitView` column's minimum at run
  time was judged the larger risk for C-100 (it changes the constraints
  the holder works with, and a window shrink would then take width from
  the list and the sidebar). Instead, when a divider drag or a window
  shrink leaves the conversation beside a pushed panel below `Pmin` (or
  the window below 900 pt), the panel switches to overlay **once the mouse
  is up**, never in the middle of the drag; until then the conversation is
  squeezed. Divider 0 drags (reading pane held) do not touch the panel. A
  drag of the panel's own edge resizes it against the conversation during
  the drag and, on mouse-up, applies the proportional rule to divider 1.
- Window shrinking with the panel pushed: the reading pane's column takes
  the shrink, as today (sidebar and list keep their widths), and the panel
  switches to overlay as above. What the list gave on opening is kept and
  given back when the panel closes. Growing the window again does not
  switch back on its own; the next open does (simpler, no flicker).
- Divider 1 is moved only on the next main-queue turn after a mouse-up or
  a key-down, and never while a mouse button is down (a layout change in
  the middle of a window-resize drag waits for mouse-up). When the
  three-pane split goes away with the panel pushed (focus, another layout,
  quit), the list gets back what it gave first, so the next three-pane
  layout or launch does not take the width twice.

Closing:

- The panel's width `W` goes back to the list and the pane in the
  proportion they have at that moment: divider 1 moves to
  `S + L + W × L/(L + P)`, where `L` and `P` are the current list width and
  conversation-area width. If the user did not drag meanwhile, this is
  exactly the width each had before opening; if they did, their latest
  proportion is kept. Nothing is stored for it. The third column's minimum
  goes back to `Pmin`.
- An overlaid panel closes without any resize, except one that was pushed
  first: the list gets back what it gave (see window shrinking above).

Other layouts:

- **List only** (reading pane hidden): the panel sits inside the list
  column, the list gives the whole width down to `Lmin`; same steps 2–4 with
  `P = Pmin = 0`. The sidebar does not move (divider 0 is the only divider;
  its position is not set).
- **Compact** and **focus**: one visible content column; the panel pushes
  inside it if the column keeps `Pmin`, else overlays. Mode never changes.
- **Side-by-side compose** and the full-window conversations style: the
  panel attaches to the last column with the same rule.
- **Below 900 pt** window width: always overlay.
- Rounding: widths are rounded to whole points, the remainder going to the
  reading pane.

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

### 8.4 Header and date picker [P]

- The header keeps `Today` and the `<` `>` arrows. The date is short and
  localized ("Wed, 2 Dec"; template `EEEdMMM`) in a borderless button with a
  small chevron, as Gmail's side panel. Its accessibility label is the full
  date ("Wednesday, 2 December"), with the hint "Choose a day".
- The button opens a popover with a month grid (`CalendarDatePicker`):
  - the month title with `<` / `>` to change month;
  - weekday initials from the calendar's first weekday (the user's locale);
  - days of the adjacent months in grey, always 5 or 6 rows
    (`CalendarMonthGrid`, unit-tested);
  - the day on screen filled with the accent colour, today ringed.
- A click on a day moves the panel to that day and closes the popover.
  Selecting an event is cleared while the picker is open, so Return and
  Space belong to the picker.
- Keyboard and VoiceOver: Escape closes the popover (NSPopover's own).
  Each day is a button with its full date as label ("Wednesday, 2 December
  2026, today"), the picked day has the selected trait, and the grid is a
  container labelled "Choose a day". Deferred: arrow-key navigation and
  Return/Space on a keyboard day. XCUITest does not deliver keys to the
  popover's window (CI trace: events arrive for the main window), so they
  could not be tested; no untested key code ships.
- Event colour menu (editor): each dot is an `NSImage` circle with
  `isTemplate = false`; as a symbol with `foregroundStyle` in a macOS menu
  `Picker` it was a template and every entry took the accent colour.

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
  default): different purposes, different defaults. Confirmed by the owner (DEC-112).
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

As Gmail: a click on an event selects it (highlighted, one at a time; a
click on an empty slot or another day clears it; drag still moves and
resizes). A double click, or Return or Space on the selected event, opens
the popover; VoiceOver's default action opens it too. A right click shows
the event's actions: Open, Edit, Delete (or "Remove from calendar"), and
Yes / No / Maybe for an invitation, with the popover's permissions, dimmed
where the popover dims them, and the same "This event / All events" and
guest prompts behind them. The popover: title; date and time with zone; recurrence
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
- Delete, as Gmail: "Event deleted · Undo" for 10 s, then the delete goes;
  closing the panel, the Mac going to sleep or offline, or quitting the app
  (which waits at most 3 s for it) before then sends it at once (only Undo
  cancels). The notice and its timer live in `CalendarIntegration`, so the
  delete goes even with the panel or the window closed, and a layout change
  keeps the notice. The event stays hidden until Google answers; if the
  delete did not go (offline, refused), the event comes back and the
  panel's banner says "“Title” was not deleted." with the reason, at its
  next opening if it was closed; a request that may have reached Google
  says "Couldn't confirm that “Title” was deleted. Check Google Calendar."

### 10.5 Recurring events [P]

The dialog before save or delete: "This event", "This and following events"
(only from the second occurrence [V]), "All events".

- This event: patch or cancel the instance id.
- All events: patch the series (`recurringEventId`), keeping each instance's
  date and moving only the time of day when the time changed. Existing
  exceptions keep their overrides [A: Calendar behaviour].
- This and following: no API operation [V] (the recurring-events guide,
  read again on 4 December 2026, only warns against changing instances one
  by one). The client inserts a new series from the instance with the
  changes and patches the old series' `RRULE` with `UNTIL` just before the
  instance. Consequences: a new event id and series, guests get a change
  and a new invitation, events changed on their own after the split lose
  their changes, RSVPs to the new series start again. Built in PR 5, with
  these limits stated under the dialog's choices (see "As built (PR 5)").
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
  addresses, never Bcc (confirmed by the owner). Time: the next full hour today [A]. Calendar: the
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
  this for AI or MCP would need a new owner decision (DEC-113).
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
| Moving divider 1 in code fights the holder or the split view's own constraints (the column minimum changes at the same time) | Order: set the new minimum after the move on open, before the move on close; the holder ignores non-drag events [V]; UI tests: sidebar width unchanged to the point across open/close, proportion restored, divider drags with the panel open still move only their neighbours (C-100) |
| On a full window with the list and pane at their minimums the panel overlays the conversation | Owner's rule; overlay keeps the button usable |
| API palette ≠ Calendar web colours | C-119; mapping table only if needed |
| "This and following" splits a series | Own PR, help text, owner test C-123 |
| Events stored locally (personal data at rest) | Encrypted DB, bounded window, DEC-019 deletes; proposed DEC-110 |
| Duplicates and wrong-account creation in the unified view | Documented limits (3.1); account always named in the picker and popover |
| Testing-mode project: refresh tokens expire, user cap | Already true for scope B; state it to the owner |
| Quota tier changes from 24/11/2026 | Read the tier page before PR 2; polling is far below limits |
| Sender-controlled text (descriptions, links) | Plain text, visible link targets, `https` only for Join |

## 16. Out of scope

Week, month, schedule views; search; undo of edits (a delete has its
10 s "Undo" notice, PR 3); reminders and notifications;
secondary time zone (3.4); offline edit queue; `syncToken` and push;
tasks; room booking; "Propose a new time"; writing the calendar choice back
to Google; creating calendars.

## 17. Decisions confirmed by the owner

Confirmed on 1 December 2026 (answers in section 20). Final; to be recorded
in `docs/registro-decisioni.md` by the orchestrator, with these numbers (the
next free ones on `origin/main`).

| DEC | Title | Content |
|---|---|---|
| DEC-109 | Calendar side panel: multiple accounts | Owner's decision 1 with the limits of 3.1: no merge of the same meeting across accounts; one calendar seen by two accounts shown once; new events default to the open conversation's account; Google colours kept even when they clash |
| DEC-110 | Calendar side panel: day view and offline cache | Owner's decisions 2 and 3: day view only; events of the shown calendars cached in the encrypted DB for today −7/+30 days, replaced at each refresh, deleted with the account or the Calendar connection; read-only offline, no edit queue; staleness note. Replaces "locally only invitation events" for this window |
| DEC-111 | Calendar side panel: placement and width | Button last in the last column's toolbar (window's top-right), never moves; panel inside that column under the toolbar; exclusive with Ask AI; width 260–480 (default 300), persisted. Opening never changes the layout mode and never the sidebar's width: the width comes from the list and the reading pane in proportion (divider 1 only); if they cannot give it above their minimums the panel opens at its widest that fits, at 260 pt at least, else it overlays, as below 900 pt; closing gives the width back in the current proportion. ⌥⌘K toggles, ⌥⌘. / ⌥⌘, move focus |
| DEC-112 | Calendar side panel: no new scope | Calendars shown chosen locally from Google's `selected`, never written back, separate from DEC-046's conflict choice; display zone = the Mac's; default length 60 minutes. No `calendar.calendarlist` or `calendar.settings.readonly` |
| DEC-113 | Calendar side panel: data stays out of AI and MCP | Event data never reaches AI context, MCP tools, search index, notifications or logs. |
| — | Future: secondary time zone | Owner's decision 4; local preference, gutter built as a list of zones (3.4) |

## 18. PR plan

Tiers as in `CLAUDE.md`. All behind `DREAMAIL_CALENDAR`.

| # | PR (branch) | Content | Tier | Size | Tests |
|---|---|---|---|---|---|
| 1 | `feature/calendar-panel-shell` | Button, panel placement inside the last column, width taken from list and pane by moving divider 1 (8.2), width/handle/persistence, Ask AI exclusivity, overlay when it does not fit, day grid with layout and overlap packing, demo calendars through a fake transport, CI UI job with the switch on. No network, no storage | Low risk | M | UI: button position in all modes, sidebar width unchanged and proportion restored across open/close, mode unchanged, divider drag with panel open (C-100), overlay fallbacks; unit: packing |
| 2 | `feature/calendar-panel-readonly` | `calendarList` colours, `colors.get`, window polling, cache tables (migration), staleness, offline read-only, calendar picker, unified/single view, popover (read-only parts), "Open in Google Calendar", no-logging test | Standard (network, storage) | L | Fake transport: window replace, account removal/disconnect purge, 410/429, picker defaults; UI with demo data |
| 3 | `feature/calendar-panel-edit` | Quick create, full editor, Meet, guest prompt and `sendUpdates`, edit/delete single events, permission table, `If-Match`/412, undo of a delete (10 s notice before sending), `events.move` | Standard (network, deletion) | L | Request bodies per case; no write offline; read-only calendars refuse |
| 4 | `feature/calendar-panel-rsvp-drag` | RSVP in the popover (shared with the invite card), drag move/resize, recurrence "This event / All events" for edit, delete, RSVP | Standard | M | Instance vs series bodies; card ↔ panel agreement |
| 5 | `feature/calendar-panel-recurrence-split` | "This and following" (new series + UNTIL patch, rollback), with its limits | Standard | M | Split bodies, COUNT, BYDAY, exceptions, rollback, first occurrence hides the option; UI on demo data |
| 6 | `feature/calendar-create-from-message` | "Create event" in the message's More menu, prefill, encrypted-message rule | Standard (sends mail text to Google) | S | Prefill from fixtures; Bcc never; PGP empty description |

As built (PR 2): the cache is migration v80 (`calendarPanelCalendar`,
`calendarPanelEvent`), with only the columns the read-only panel uses
(PR 3 adds what editing needs: etag, guest permissions, `locked`, …).
Each event stores its resolved colour (event palette, else calendar
colour) at refresh, so the palette itself stays in memory. Events are read
`orderBy=startTime`; past 8 pages the window keeps its earliest events and
the header's tooltip says "Some events could not be shown". In the unified
view a shared calendar goes to the account with the higher *effective*
access (an account whose grant reads only busy periods counts as
free/busy). The panel refreshes as well when the app becomes active or the
Mac wakes. The demo runs the real integration and cache on an in-memory
database with a fake transport. Not built in PR 2: the panel's keyboard
keys (§8.3), Maps on the location, a recurrence summary (the popover says
"Part of a recurring series").

As built (PR 3): migration v81 adds `etag`, `guestsCanModify`, `locked`,
`privateCopy`, the Meet request's state and the event's own zone to
`calendarPanelEvent`, and empties the cache once so every row has its
ETag. A write puts Google's answer straight into the cache (no window
read); a 412, or a guest list read for merging whose ETag differs from the
cached one, reads the account again and says "This event changed in
Google Calendar. Check it and try again." Guest edits are merged into
Google's own attendee list (rooms and guests past the cache's cap kept).
A move with other changes is a patch, then `events.move` under the new
ETag; `sendUpdates` on the move itself is `none`. Prompt labels follow
Google Calendar's create prompt as reported ("Would you like to send
invitation emails to Google Calendar guests?", [A] for update and cancel),
with "Back to editing" / "Don't send" / "Send". Guests are typed as
addresses separated by commas (no contact completion yet). A delete (after
the guest prompt, when there are guests) hides the event and shows "Event
deleted · Undo" for 10 s (DEC-095's notice, as Google Calendar web); the
delete is sent only when the notice ends, and sleep, going offline or
closing the panel before then leave the event in place. A new event
carries a client-made id (Google's base32hex), so a retry after a timeout
gets 409 and counts as saved; a write that times out, loses its
connection or gets a 5xx says "Couldn't confirm the change. Check Google
Calendar." and reads the account again. A refused Meet request (400/403)
saves the event without it. `events.move` keeps `If-Match` [A]: if Google
ignored it, the worst case is a move of an event changed meanwhile, with
its content intact; a separate read just before the move would still
race, so C-122 checks it on a real account instead. The
"+" button in the panel opens the full editor at the next full hour (a
keyboard and VoiceOver way to create; §8.3 keys and §14's custom actions
are still to come). Recurring events: edit and delete disabled with a note
until PR 4.

As built (PR 4): RSVP in the popover ("Going?" Yes / No / Maybe) takes
the invitation card's own calendar write (`CalendarClient.respond`: a
fresh read, the user's attendee entry only, `If-Match` of that read,
`sendUpdates=all`), so Google tells the organizer once and no e-mail goes
(DEC-100). It is offered only where the card would answer on the calendar
too: the event on the account's primary calendar, the user's own
attendee entry there, not a copy Google answers nobody for (DreaMail's
import, an event the user created, a private copy: migration v82 adds
`importedCopy` and empties the cache once). Elsewhere the buttons are
dimmed with the reason. The card now shows Google's own answer when it
answers on the calendar (`CalendarInviteFindings.calendarAnswer`), so an
answer given in the panel or on the web shows on the card; after an
answer in the panel the card's held locations are dropped and a card on
screen looks again; after an answer (or an import) on the card the panel
reads its accounts again. Drag: the body moves within the day, the
bottom 6 pt resize, both in 15-minute steps of elapsed time since
midnight (a DST day included); only timed events inside the day whose
time the table lets the user change; the block stays at its drop until
the write ends and goes back if it fails. The VoiceOver actions of §14
("Move 15 minutes earlier/later", "Make 15 minutes shorter/longer") do
the same. Recurring events: edit, delete, drag and RSVP ask "This event"
or "All events" (Google Calendar's labels; "This and following" is PR
5). "This event" writes the instance under its own ETag. "All events"
first reads the instance and refuses as a 412 if its ETag is not the
cached one, then reads the master and writes it under the master's ETag:
the instance's changed fields, and a new time of day and length on the
master's own date (wall clock in the event's zone); never `recurrence`,
never an instance, so instances changed on their own keep their changes
[A: Google's behaviour for an exception whose own field the series then
changes, to check on C-139]. "All events" refuses a move to another day
and a switch between all-day and timed (Google Calendar would change
the rule). An instance or series is never moved to another calendar.
The §8.3 keys are still not built.

As built (PR 5): "This and following events" for edit, delete and drag,
between "This event" and "All events" in the series dialog (Google
Calendar's label), with a line under the choices (DEC-126): for an edit
"“This and following events” makes them a new series: guests are
invited to it again.", plus, when later events of the series were
changed on their own (moved, or their own title, place, description or
colour), "N later events were changed on their own: their changes won't
be kept." (Google web keeps them "in many cases", Google Developers blog,
December 2013; rebuilding them through the API would take a write and a
notice per event); for a delete "“This and following events” ends the
series before this event." It is
offered only where the user may split: an edit by the organizer with
the whole guest list in hand (a guest who may modify would become the
new series' organizer), a delete that is not a guest's "remove from my
calendar"; never for an
RSVP (an answer is the instance's or the series'). Before the dialog
the panel reads the instance and the master: on the series' first
event (its `originalStartTime` day is the master's first day) the
choice is not shown, as in Google Calendar [V]; offline or if the read
fails it is shown and Save says why it cannot go. The rule handling is
pure (`CalendarRecurrenceSplit`): the old series keeps its rule with
`COUNT` removed and `UNTIL` set, a DATE (the day before) for an all-day
series, else UTC one second before the instance's original start (RFC
5545; Google web writes the end of the previous day [A], the same
events for any daily or longer rule); the new series starts at the
edited instance with the same rule, `COUNT` recounted (`COUNT` less the
rule's events before the split, EXDATE not subtracted, RFC 5545), a
former `UNTIL` carried to the end of the same last day in the new
series' form (DATE or UTC), all-day ↔ timed allowed. A new day (measured from the day the
instance is on now, so renaming an event moved on its own moves no
rule) moves the rule with it: every `BYDAY` weekday of a weekly rule, the
`BYMONTHDAY` or the `nBYDAY` (`-1` kept as last) of a monthly one;
anything else (several month days, a yearly date, `BYMONTH`) is refused
with "use Google Calendar". Rules are expanded (to recount `COUNT`)
only for what Google's editor makes: DAILY, WEEKLY, MONTHLY, YEARLY
with INTERVAL, BYDAY, BYMONTHDAY, BYMONTH, WKST; a sub-daily FREQ,
several RRULEs, RDATE or EXRULE are refused before any write, and
`BYSETPOS` or another unknown part only where COUNT or a day change
needs it; BYHOUR/BYMINUTE/BYSECOND always, and INTERVAL or COUNT above
10,000 wherever they are read (a rule is the series owner's text, so no
arithmetic may overflow). Times and zones: days are read in the series' own zone
(`start.timeZone`, else the calendar's), the new series' wall clock in
the event's zone, so a split across a DST change keeps the hour.
Deleted events after the split (cancelled instances from
`events.instances` with `showDeleted`, and the master's EXDATEs) go to
the new series as EXDATE at its new time, so they stay deleted; the
read looks from a week before the split to two years after it [limit:
a deleted event further on comes back]. Order and rollback: nothing is
written before Save; reads first (the instance under its cached ETag,
whole, as the new series' template, so the description stays Google's
HTML, with reminders, visibility, guest settings and the Meet link;
then the master and its ETag); then `events.insert` of the new series
(client-made id, the guest prompt's `sendUpdates`, guests' answers
reset, the user's own kept), then `events.patch` of the master's
`recurrence` alone under its ETag; a new start earlier than the
instance's own ends the old series before that start instead (refused
if the old series would be left empty), so no day is in both. A Meet
link Google refuses to copy is dropped and the panel says so. If the patch is refused, the new
series is deleted again (same `sendUpdates`) and the panel says why
(412: changed elsewhere); if its outcome is unknown (timeout, 5xx), the
master is read back: the lines sent count as saved, the lines read
before as unchanged (undone), anything else as unknown (nothing undone,
"Couldn't confirm the change"); a
failed undo says "The following events were saved as a new series, but
the original series could not be ended. Check Google Calendar." Last,
events Google still lists under the old series from the split on
(changed on their own) are deleted, each under its ETag, from the instance's original start on
(`sendUpdates=none` after an edit, whose new series invited the guests;
the cancel prompt's choice after a delete) [A: whether Google drops
them itself when the rule ends; to check on C-139]. A delete "this and
following" is the master's patch alone (with the cancel prompt's
choice), then the same clean-up; meanwhile the events
from the instance on stay hidden behind "Event deleted · Undo". The
demo's stand-up now began two weeks ago, so the option shows from
today; the demo expands created series and honours `UNTIL`.

As built (PR 6): "Create event" sits in the message's More menu after
"Filter messages like this" (`MessageActions.createEvent`), only with
`DREAMAIL_CALENDAR` on and Calendar connected for the message's account
with a grant that writes events (read from the database once per account
when a message header shows). The item builds the prefill
(`CalendarMessageEvent`) and opens the panel if closed; the panel opens
its full editor (PR 3), with nothing sent before "Save", then the PR 3
create path with its guest prompt and `sendUpdates`. Title: the subject
without any run of `Re:`, `Fwd:`, `Fw:` (any case), on one line, within
the title's 500 characters. Description: the message's stored text
(`bodyText`, which is the HTML as text when there is no text part),
cleaned with `CalendarInvite.textSafe` (control, bidi and invisible
characters removed, line breaks kept) and capped at 8,000 characters
with "…"; the create escapes `& < >` as `importBody` does. Guests: the
addresses of From, To and Cc, lower-cased, each once, without the
user's own (accounts, send-as aliases, and the calendar's account);
Bcc is never read; group syntax and non-addresses are dropped; no
guest cap beyond the editor's own (more than 100 guests: Save refused
with the editor's message). Time: the next full hour from now, today
or after midnight, 60 minutes, as the "+" button; the panel turns to
that day. Calendar: the message account's primary, else its first
writable calendar; none, or offline: the panel's banner says why and
no editor opens. Encrypted: an armored OpenPGP message in the stored
text, a PGP/MIME message with no stored text, or the OpenPGP check's
verdict (encrypted, decrypted or not) give an empty description and
the editor's note "The message is encrypted: its text is not copied to
Google Calendar."; the decrypted text is never read; a signed message
copies its text. The request lives in memory and is dropped if the
panel has not seen it within 30 s. A panel without the account's
calendars cached (never opened before) keeps the request until its
first refresh ends, then opens the editor (2 minutes at most); "no
writable calendar" is said only once that refresh found none. The
encrypted rule also takes the structure recorded at sync
(`Message.isEncrypted`), and the title drops invisible characters too.
Nothing logs (DEC-113).

Changed from the expected shape: PR 1 of the request is split into 1 and 2
(network-free shell first, lowest-risk review of the layout, which is the
riskiest part for C-100); recurrence "this and following" is split from
drag and RSVP because it is the only part without API support.

## 19. Manual checks (proposed C-ids)

Next free after C-117 on `origin/main` and every remote branch (checked
1 December 2026).

- **C-118** Layout: the Calendar button stays at the window's top-right
  with the panel open and closed, in three panes, list only, compact,
  focus, side-by-side compose; opening never changes the layout (compact
  stays compact, three panes stay three panes) and never the sidebar's
  width; the list and the reading pane shrink in proportion, and closing
  gives each back its width; with the list and pane near their minimums the
  panel opens narrower, and then overlays; shrinking the window with the
  panel open switches it to overlay without collapsing the sidebar;
  dragging both dividers with the panel open changes only the two columns
  beside each (C-100); panel width drag, persisted across relaunch; open
  state persisted; below 900 pt the panel overlays; Ask AI and Calendar
  close each other; ⌥⌘K, ⌥⌘., ⌥⌘,.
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
- **C-125** "Create event" from a message: the item in More only with
  Calendar connected with write access; the panel opens on the full
  editor, nothing in Google before Save; title without `Re:`/`Fwd:`,
  description as plain text (8,000 characters at most), next full hour,
  the account's primary; guests From + To + Cc without own addresses,
  never Bcc; the guest prompt on Save; an encrypted message leaves the
  description empty with its note, a signed one copies its text;
  offline says so. Steps in `docs/piano-sviluppo.md`.
- **C-126** VoiceOver: navigate events, hear time, calendar and response;
  create via the custom action; move an event by 15 minutes.
- **C-127** Click model and writes against refreshes: click selects,
  double click / Return / Space opens, right-click menu; delete then close
  the panel, sleep or go offline during "Undo"; change an event's calendar
  and length, check it in Google Calendar on the web, come back: the event
  stays where it was moved.

## 20. Open questions: answered by the owner (1 December 2026)

1. Six-PR order, network-free shell first: **accepted**.
2. Panel calendar choice separate from the conflicts choice (DEC-046):
   **accepted**.
3. Cache window today −7 / +30 days: **accepted**.
4. Opening the panel switching to compact: **changed**. The panel never
   changes the layout mode; its width comes from the list and the reading
   pane, never the sidebar; it opens narrower, then overlays, when they
   cannot give it; closing gives the width back in proportion (8.2,
   DEC-111).
5. Overlay below 900 pt: **accepted**.
6. Event data never in Ask AI or MCP: **accepted** (DEC-113).
7. "Create event" guests From + To + Cc, never Bcc: **accepted**.
8. Shortcut ⌥⌘K: **accepted**.

No question is open. Still to verify on real accounts: the [A] items, in
particular C-119 (colours) and C-122 (prompt labels).
