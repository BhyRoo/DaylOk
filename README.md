# Kynora

![Kynora — Track Your Day. Grow Every Day.](docs/screenshots/banner.png)

**Track Your Day. Grow Every Day.**

Kynora is a daily activity & progress tracker for macOS. Capture work in
seconds, plan each morning, track what you actually did, and export the record
to Excel — including a Gantt chart.

Everything is stored locally in SQLite. No account, no telemetry, and Kynora itself makes no network connection. Two optional features, both off until you turn them on, let data leave your Mac through other apps: a backup copy in your cloud folder, which the cloud app uploads, and progress emails sent through Mail. Calendar events are read on your Mac through macOS (EventKit); only their ids and times are remembered, to notice what is new.

Kynora lives in the Dock *and* the menu bar: closing the window leaves it running quietly in the menu bar (configurable in Settings → General) so the day stays one click away without a window taking up space.

![Dashboard](docs/screenshots/dashboard.png)

| Today | Task details |
|---|---|
| ![Today](docs/screenshots/today.png) | ![Task details](docs/screenshots/task-detail.png) |

| Today Planning: Today's plan | Today Planning: Today's Gantt |
|---|---|
| ![Today Planning: Today's plan](docs/screenshots/today-planning.png) | ![Today Planning: Today's Gantt](docs/screenshots/today-planning-gantt.png) |

| Upcoming calendar with the day panel | Quick Add |
|---|---|
| ![Upcoming calendar with the day panel](docs/screenshots/upcoming.png) | ![Quick Add](docs/screenshots/quick-add.png) |

| Backlog | Trash (a tab in Backlog) |
|---|---|
| ![Backlog](docs/screenshots/backlog.png) | ![Trash (a tab in Backlog)](docs/screenshots/trash.png) |

| Reports & Analytics | Daily Review |
|---|---|
| ![Reports & Analytics](docs/screenshots/reports.png) | ![Daily Review](docs/screenshots/daily-review.png) |

---

## What it does

| | |
|---|---|
| **Quick capture** | ⌘N in Kynora, or ⌃⌥N from any app (adjustable). Type one line — `Restore staging from backup !critical ~2h tomorrow at 09:30` — and the category, priority, duration, day and recurrence are parsed or inferred from your own history. A **Date** row is always in view — Backlog, Today, Tomorrow or any other date — and *Add details* lets you set a deadline. |
| **Today** | Planning and doing in one place. Until today's plan is confirmed, Today invites you to plan the day; afterwards it is your workload, in two tabs like the planning sheet: **Today's plan** (a progress card and the plan's task list) and **Today's Gantt** — a chart with **one row per task** (and per meeting): the planned slot as an outline, and the actual work as solid bars built only from Start, Pause and Complete (pauses show as gaps, a running task grows to the *now* line). Each row shows actual / plan time and % done; a finished task shows how much faster or slower than planned it was. The progress card sums up tasks done, actual vs plan, and story points against your velocity. The Gantt fills the page, and its time axis widens to whatever happened (an early start, a late finish). The working-hours button moves just this day's hours: start late and the day shifts (10:00–19:00), or allow up to 2 hours of overtime, shown as a band on the Gantt. Capacity and free-slot suggestions follow. |
| **Today Planning** | A planning sheet with the day's review buckets on the left — carried-over and still-running work from earlier days, deadlines today, unscheduled high priority, recurring occurrences, your Backlog, upcoming deadlines and pattern-based suggestions — and two tabs on the right: **Today's plan** (the tasks on today with their time, duration and points) and **Today's Gantt** (plan vs actual, meetings included; click a row to jump to it on the plan). Give each task its time from the free slots that fit (or *Fit all into free time*), set durations, reorder, then confirm. It opens by itself whenever you move a task into today, with that task ready to place. |
| **Smart recurrence** | Kynora mines your completed work for repeating patterns (daily, weekday, weekly, monthly, every *n* days) and proposes a rule with the evidence behind it. Nothing repeats until you approve it. |
| **Priorities that mean something** | Critical and high work is ordered first, warned about earlier, and must be explicitly completed or rescheduled — it is never dropped silently. |
| **Story points & velocity** | Give a task a weight (1, 2, 3, 5, 8, 13…) in the task detail or while planning. Completed points per working day make up your velocity, and Today Planning warns when the day's planned points are well above it. |
| **Execution tracking** | Start / pause / resume / complete with real work sessions. A task is always started before it can be completed: it shows only **Start** until then, **Pause or Resume + Complete** while it is being worked on, and only **Reopen** once it is closed (two tasks at once by default, adjustable in Settings → Workday; starting one more asks which one to stop), progress notes, delay reasons, and an append-only activity timeline per task. |
| **Upcoming calendar** | A month calendar of planned work *and* your meetings. Connect your macOS calendars (iCloud, Google, Exchange…) to see events and unanswered invitations next to tasks — events are drawn with their calendar's colour bar, tasks as chips with a checkbox. Clashes on a day are flagged, and any event can be added as a task with one click so it counts in your plan. Click a day to list it in a panel on the right; click a task there to open its details in the same panel, without covering the calendar. Backlog deadlines show on the day they are due, and finished work folds into "N done". Kynora only reads your calendars. |
| **Drag & drop, day load** | Drag a task to another day on the Upcoming calendar. A bar on each day shows how full it is: task estimates and meetings against that day's working hours. |
| **Many at once** | Select tasks in the Backlog, all with one click, to schedule, prioritise, categorise, complete or delete them together; in the Trash, to restore or delete for good. |
| **Backlog tabs** | *Backlog*, *Scheduled*, *Done*, *All* and *Trash*, each with its count. Every task on the Upcoming calendar, finished ones included, is also listed here under the same day, with search and filters. |
| **Trash** | A tab inside Backlog rather than its own sidebar item. Deleting moves a task to the Trash with an *Undo* banner — status, plan, notes and history intact. Restore it, delete it permanently, or empty the Trash; anything older than 30 days is removed automatically. |
| **Checklists** | Break a task into steps; its progress follows the steps you tick. |
| **Projects** | Group tasks under a goal with its own progress and target date. |
| **Habits** | Daily or weekly habits with streaks and a monthly summary, separate from tasks so they never affect capacity or velocity. |
| **Focus** | A focus timer for one task with a break after it, recorded as ordinary work time. |
| **Search** | ⌘K finds tasks and work notes from any page. |
| **Attachments** | Attach files or grab a screenshot straight into a task's detail panel — no separate app, no manual filing. |
| **Reminders** | macOS notifications with buttons: plan your day at the start of the workday (repeats until planned), time to start, not started yet, estimate used up, a timer left running, meetings (with *Join* when there is a video link), deadlines and overdue work. Every number of minutes is set in Settings → Reminders. Pause them all for an hour from the menu bar, or keep them to working hours. |
| **Bell** | At the far right of the title bar on every page: task reminders, work still to plan today and events new in your calendars, with Start, Snooze, Tomorrow or Plan right there. The number is what you have not seen yet. |
| **Automatic backup** | Off until you turn it on. Daily or weekly copies on this Mac, attachments included, kept as long as you choose. |
| **Cloud copy** | Optional extra copy in iCloud Drive, Google Drive, OneDrive or any folder: everything or only the parts you choose, with an optional password. |
| **Screenshots** | Optional and off by default: a small screenshot every few minutes *while a task is running*, kept with that task and in reports. The menu bar always shows when it records; you can pause, delete, and leave out apps. An optional progress summary can go out through Mail. |
| **Daily review** | What finished, what slipped and why, planned vs actual time, and one click to carry the rest into tomorrow with its history intact. |
| **Weekly review** | Last week in numbers, work that keeps slipping, and a start on the next week. |
| **Analytics & insights** | Daily, weekly and monthly completion, time accuracy, and category/priority distribution, plus your most productive hours, categories that overrun and common delay reasons. Quick Add suggests durations from the time similar work really took. |
| **Excel export** | An `.xlsx` with Task Summary, Daily Work Log, Productivity Report and a visual Gantt chart, plus Screenshots if you use them. Opens anywhere; no Kynora needed to read it. |
| **Menu bar** | A status item shows what is running right now, lets you start/pause/complete today's tasks, and opens Quick Add or the Daily Review — all without bringing the window forward. |

---

## Install

Requires macOS 15 or later. Swift 6.2 toolchain (Command Line Tools are enough —
Xcode is **not** required).

```bash
git clone <this repo> && cd todo-notes
./Scripts/package.sh            # builds build/Kynora.app
cp -R build/Kynora.app /Applications/
open /Applications/Kynora.app
```

The first launch creates `~/Library/Application Support/Kynora/kynora.sqlite`
and seeds the default categories. Upgrading from DaylOk (the app's previous
name)? The first Kynora launch moves your existing
`Application Support/DaylOk/` folder over automatically. Because the bundle
identifier changed, macOS asks for notification permission again, and
*Open Kynora at login* has to be switched on again in Settings.

> The bundle is signed ad-hoc. macOS may ask you to confirm the first launch
> (right-click → Open). Notifications require the bundle to be signed, which
> the packaging script does for you.

If reminders never appear, check **System Settings → Notifications → Kynora**;
macOS remembers a refusal. To verify the whole notification path end to end:

```bash
KYNORA_NOTIFICATION_SELFTEST=1 /Applications/Kynora.app/Contents/MacOS/Kynora
```

It reports the permission state, schedules real reminders, reads them back from
the system and cancels them again.

### Running from source

```bash
swift run Kynora          # runs unbundled: no icon, no notifications
./Scripts/test.sh         # the full test suite
```

---

## Keyboard

| Action | Shortcut |
|---|---|
| Quick Add | ⌘N |
| Quick Add from any app | ⌃⌥N (Settings → General) |
| Search tasks and notes | ⌘K |
| Dashboard / Backlog / Today | ⌘1 / ⌘2 / ⌘3 |
| Upcoming / Recurring / Reports | ⌘4 / ⌘5 / ⌘6 |
| Trash (the Backlog page's Trash tab) | ⌘7 |
| Habits / Projects | ⌘8 / ⌘9 |
| Daily Review / Weekly Review | ⇧⌘R / ⇧⌘W |
| Select all (while selecting in Backlog) | ⇧⌘A |
| Export report | ⌘E |
| Settings | ⌘, |
| Open the menu bar | click the Kynora icon in the menu bar |

### Quick Add syntax

Everything is optional; plain text works fine.

```
Check replication status            → category and duration inferred from history
… !critical  !high  !medium  !low   → priority
… ~45m  ~1h30m  20min               → estimate
… #infrastructure                   → category
… today / tomorrow / friday / next monday
… at 09:30  @14:00  at 3pm          → start time
… by friday                         → deadline
… every weekday / every day / every 3 days / every monday / monthly
```

---

## Menu bar & running in the background

Kynora installs a menu bar status item (a checklist when idle, a timer while a task is running, a record sign while screenshots are being taken) with:

* **Working on** — the running tasks (two at once by default) and how long each has been running, with Pause/Complete.
* **Today** — your remaining open tasks, one click to start any of them.
* **Pause Reminders for 1 Hour**, and pausing screenshots while they are on.
* **Quick Add…**, **Open Kynora**, **Daily Review…**, **Settings…**, **Quit Kynora**.

By default, closing the main window does **not** quit the app — Kynora keeps
running in the menu bar, exactly like it would if you'd minimised it. Reopen
the window from the menu bar, or by clicking the Dock icon.

Both of these are controlled in **Settings → General**:

* *Show Kynora in the menu bar* — hide/show the status item. It always shows while periodic screenshots are on.
* *Keep running when the window is closed* — turn off to make closing the
  window quit Kynora, like an ordinary single-window app.
* *Open Kynora at login* — registers Kynora as a login item via
  `SMAppService` (no separate helper needed); macOS may ask you to approve it
  once in System Settings → General → Login Items. *When opened at login*
  decides whether Kynora stays in the menu bar (default) or opens its window.

---

## Project layout

```
Sources/
  Domain/       entities, task state machine, engines, repository protocols (Foundation only)
  Persistence/  SQLite actor, migrations, stores (TableMapping), backup/restore, archive
  XLSXKit/      dependency-free .xlsx writer (ZIP + OOXML)
  Services/     task/planning/recurring/notification/export services, queries, DI container
  UI/           SwiftUI screens, shared AppModel (router, errors, clock), components, menu bar
  Kynora/       @main app, menus, window, app delegate
Tests/
  DomainTests/ PersistenceTests/ ExportTests/ WorkflowTests/
Scripts/
  package.sh  test.sh  make-icon.sh
docs/
  ARCHITECTURE.md  TASKS.md  FEATURES.md  done/  screenshots/
```

Dependencies point inward only: the domain imports nothing, the UI never reaches
the database (it reads through `TaskQueries` and the services), and business
rules never import SwiftUI. Every multi-table change is one transaction
(`ChangeSet`), and every status change goes through the `TaskLifecycle` state
machine. See
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the schema, the data-integrity
rules and the trade-offs behind each decision.

---

## Data, backup and privacy

* Everything lives in `~/Library/Application Support/Kynora/kynora.sqlite`.
  Attached files live alongside it, under `Kynora/Attachments/<task id>/`.
* **Settings → Backup** makes complete backups: a folder ending in
  `.kynorabackup` with the database (a `VACUUM INTO` snapshot), the attachment
  files and a small manifest. Make one at any time, or turn on automatic
  backups and choose how often, where, and how long to keep them. Old automatic
  backups are removed only after a new one succeeded; the newest, and any you
  made yourself, always stay.
* **Cloud copy** (Settings → Backup): Kynora puts finished backups in the folder
  of a cloud app on this Mac, never the database in use. That app does the
  upload, so Kynora needs no account and cannot tell whether it has finished.
  With a password the copy is encrypted (AES-256); a forgotten password cannot
  be recovered. A copy of only some data is *added* to what is there when you
  restore it.
* **Screenshots** (Settings → Screenshots) are off until you turn them on and
  confirm. They are taken only while a task runs, never when the screen is
  locked, and stay on this Mac as small files, up to 500 MB or 30 days unless
  you choose otherwise. They are not part of backups. Only turn this on for
  yourself, or with the permission of whoever uses the Mac.
* **Progress emails** are off by default, open in Mail for you to check first
  unless you change that, and describe time without a running task in words only.
* A restore checks the file first — integrity and schema version — and never
  touches your data if it is not a valid Kynora backup. It replaces the
  database, adds the backup's attachment files without removing any, and is
  live straight away. Database-only backups from older versions still work.
* **Settings → Data** exports/imports a portable JSON archive: tasks, notes,
  sessions, recurring rules, reminders, attachment records, settings and
  recommendation decisions, but not the attachment *files*. An import is
  all-or-nothing.
* **Settings → Data → Clean up** removes leftover sample tasks, or resets Kynora:
  tasks and history only, or everything. A complete backup is made first; if
  that fails, nothing is erased.
* Deleting a category never deletes its tasks — they keep the name for the
  record. Deleting a recurring rule never deletes the work it already generated.
  Deleting a *task* moves it to the **Trash** for 30 days; only deleting it
  permanently (or emptying the Trash) removes it with its sessions, notes and
  attachment files.
* **Settings → Data → "Try example data…"** opens a completely separate
  `example.sqlite` database seeded with a few weeks of sample work, auto-seeded
  the first time and freely reloadable — your real `kynora.sqlite` is never
  opened, read or written while you're looking at it. Switching back and forth
  takes effect on the next launch.
* **Calendar access** is optional and read-only. Turn it on from *Upcoming → Connect Calendar*; choose which calendars show from the *Calendars* menu. Accepting or declining invitations stays in Calendar.app.
* The activity timeline is append-only: rescheduling and carrying over *add* to
  history rather than overwriting it.

---

## Tests

```bash
./Scripts/test.sh
./Scripts/test.sh --filter EpochDayTests   # one suite or test
```

Use the script rather than plain `swift test`: with only the Command Line
Tools installed, the swift-testing macro plugin has to be passed explicitly.

Covers recurrence maths (including DST, month-end clamping and midnight
crossings), workload and priority rules, pattern mining, the natural-language
parser, day numbers across time zones and calendars, SQLite persistence and
migrations, backup/restore and archive round-trips, restart durability, the
reminder pipeline, the running-task limit, the full capture → plan → execute →
review journey, and the Excel export down to individual Gantt cells and
byte-identical output across locales.

Looking at the UI without Xcode:

```bash
KYNORA_SNAPSHOT_DIR=build/snapshots ./build/Kynora.app/Contents/MacOS/Kynora
```

The app seeds a temporary demo database, captures every screen to PNG, and
quits — your own data is never touched.
