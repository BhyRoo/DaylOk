# Kynora

**Track Your Day. Grow Every Day.**

Kynora is a daily activity & progress tracker for macOS. Capture work in
seconds, plan each morning, track what you actually did, and export the record
to Excel — including a Gantt chart.

Everything is stored locally in SQLite. No account, no network, no telemetry.

Kynora lives in the Dock *and* the menu bar: closing the window leaves it running quietly in the menu bar (configurable in Settings → General) so the day stays one click away without a window taking up space.

![Dashboard](docs/screenshots/dashboard.png)

| Today Planning | Workload + task inspector |
|---|---|
| ![Today Planning](docs/screenshots/today-planning.png) | ![Workload](docs/screenshots/task-detail.png) |

| Reports & Analytics | Daily Review |
|---|---|
| ![Reports](docs/screenshots/reports.png) | ![Daily Review](docs/screenshots/daily-review.png) |

---

## What it does

| | |
|---|---|
| **Quick capture** | ⌘N anywhere. Type one line — `Restore staging from backup !critical ~2h tomorrow at 09:30` — and the category, priority, duration, day and recurrence are parsed or inferred from your own history. |
| **Today Planning** | Six review buckets: carried-over work, deadlines today, unscheduled high priority, recurring occurrences, upcoming deadlines, and pattern-based suggestions. Arrange the order, watch the workload meter, confirm the plan — and once the day is under way, a live countdown shows how much of it is actually left and whether what's still open will fit. |
| **Smart recurrence** | Kynora mines your completed work for repeating patterns (daily, weekday, weekly, monthly, every *n* days) and proposes a rule with the evidence behind it. Nothing repeats until you approve it. |
| **Priorities that mean something** | Critical and high work is ordered first, warned about earlier, and must be explicitly completed or rescheduled — it is never dropped silently. |
| **Workload** | A Gantt-style timeline of today's scheduled tasks — overlapping times are packed into separate lanes and flagged, so a double-booking is visible at a glance instead of discovered the hard way. |
| **Execution tracking** | Start / pause / resume / complete with real work sessions (two tasks at once by default, adjustable in Settings → Workday; starting one more asks which one to stop), progress notes, delay reasons, and an append-only activity timeline per task. |
| **Attachments** | Attach files or grab a screenshot straight into a task's detail panel — no separate app, no manual filing. |
| **Reminders** | macOS notifications for task starts, deadlines (lead time scaled by priority), overdue work, plus morning-planning and end-of-day nudges. |
| **Daily review** | What finished, what slipped and why, planned vs actual time, and one click to carry the rest into tomorrow with its history intact. |
| **Analytics** | Daily, weekly and monthly completion, time accuracy, and category/priority distribution. |
| **Excel export** | Four-sheet `.xlsx`: Task Summary, Daily Work Log, Productivity Report, and a visual Gantt chart. Opens anywhere; no Kynora needed to read it. |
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
| Dashboard / Today Planning / Workload | ⌘1 / ⌘3 / ⌘4 |
| Inbox / Upcoming / Recurring | ⌘2 / ⌘5 / ⌘6 |
| Reports | ⌘7 |
| Daily Review | ⇧⌘R |
| Export report | ⌘E |
| Settings | ⌘, |
| Open the menu bar | click the ⬜/⏱ icon in the menu bar |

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

Kynora installs a menu bar status item (⬜ idle, ⏱ while a task is running) with:

* **Working on** — the running tasks (two at once by default) and how long each has been running, with Pause/Complete.
* **Today** — your remaining open tasks, one click to start any of them.
* **Quick Add…**, **Open Kynora**, **Daily Review…**, **Settings…**, **Quit Kynora**.

By default, closing the main window does **not** quit the app — Kynora keeps
running in the menu bar, exactly like it would if you'd minimised it. Reopen
the window from the menu bar, or by clicking the Dock icon.

Both of these are controlled in **Settings → General**:

* *Show Kynora in the menu bar* — hide/show the status item.
* *Keep running when the window is closed* — turn off to make closing the
  window quit Kynora, like an ordinary single-window app.
* *Open Kynora at login* — registers Kynora as a login item via
  `SMAppService` (no separate helper needed); macOS may ask you to approve it
  once in System Settings → General → Login Items.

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
  ARCHITECTURE.md  TASKS.md  screenshots/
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
* **Settings → Data** makes a consistent backup of the database (a
  `VACUUM INTO` snapshot), restores one, or exports/imports a portable JSON
  archive. A restore checks the file first — integrity and schema version —
  and never touches your data if the file is not a valid Kynora backup; a
  successful restore or import is live straight away, settings and reminders
  included — no relaunch. The
  JSON archive covers tasks, notes, sessions, recurring rules, reminders,
  attachment records, settings and recommendation decisions, and an import is
  all-or-nothing. Neither includes the attachment *files* themselves: copy the
  `Attachments` folder by hand to keep those.
* Deleting a category never deletes its tasks — they keep the name for the
  record. Deleting a recurring rule never deletes the work it already generated.
  Deleting a *task* does remove its attachments, files included — there is
  nothing left to keep a record of.
* **Settings → Data → "Try example data…"** opens a completely separate
  `example.sqlite` database seeded with a few weeks of sample work, auto-seeded
  the first time and freely reloadable — your real `kynora.sqlite` is never
  opened, read or written while you're looking at it. Switching back and forth
  takes effect on the next launch.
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
