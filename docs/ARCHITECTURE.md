# Kynora — Architecture

> Kynora — Track Your Day. Grow Every Day. A daily activity & progress tracker for macOS.
> "Recording a task should take seconds; planning and tracking happen naturally through the day."

## 1. Technical decisions & trade-offs

| Decision | Choice | Rationale / trade-off |
|---|---|---|
| UI | SwiftUI + AppKit bridges | Native look, low memory. AppKit only for window/menu/status-item details SwiftUI can't do. |
| Persistence | **SQLite3 (libsqlite3) behind repository protocols** | SwiftData's `@Model` macro plugin is not present in the Command Line Tools toolchain (no Xcode on this machine) — verified blocker. SQLite is also lighter (no CoreData stack), gives explicit, testable migrations and predictable query cost. Trade-off: we hand-write mapping code; mitigated by a generic `TableMapping` protocol (one per store) that generates upsert SQL and row decoding, plus typed `SQLValue`/`Row` helpers. |
| Project format | SwiftPM package + packaging script producing `Kynora.app` | No Xcode available. Trade-off: no XCUITest; critical workflows are covered by headless integration tests that drive the real view models + real database. |
| Concurrency | Swift 6 strict concurrency. Domain = `Sendable` value types. Persistence = one serial actor owning the SQLite handle. | No data races by construction; SQLite handle never crosses threads. |
| Observability | `os.Logger` structured logging per subsystem | Zero-cost when disabled, visible in Console.app. |
| `@State` | `@ViewState`, a wrapper over SwiftUI's `State` property wrapper | In the macOS 26 SDK `@State` is a **macro** whose `SwiftUIMacros` plugin ships only with Xcode. The underlying `State` property wrapper is still in the SDK and SwiftUI traverses nested `DynamicProperty` members, so the wrapper behaves identically. Renaming it back to `@State` in Xcode is a pure find-and-replace. |
| Excel export | Own `XLSXKit` (OOXML writer: zip + deflate via `Compression`, CRC32) | No third-party dependency, no network fetch, full control of styles/conditional formatting needed for the Gantt sheet. Trade-off: we implement only the OOXML subset we need. |
| Gantt in Excel | Cell-matrix Gantt (one column per day) + styles + conditional formatting + frozen panes | Renders in Excel/Numbers/LibreOffice with no chart runtime, stays editable by hand. Trade-off: not a native Excel "chart object" — but Excel has no built-in Gantt chart type anyway; this is the standard professional approach. |
| Overdue detection | Derived at read time from `dueAt`/`plannedDay` vs now, never a stored status | A stored flag goes stale while the app sleeps. Delay *reasons* and state transitions are stored. |
| Writes | One `PersistenceWriting.commit(_ ChangeSet)` per use case, executed as a single SQLite transaction; optional `preconditions` are checked inside it | A use case touches several tables (task + events + session + reminders). Doing it as one transaction means a failure never leaves half a change, and rules that depend on current data (at most `ConcurrencyPolicy.limit` running tasks) are checked race-free in the same transaction instead of read-then-write. |
| Task state | `TaskLifecycle` state machine returns a `TaskMutation` (new task + events + session start/stop); services only persist it | Every status change — including reschedule and unplan — goes through one table of allowed transitions, so illegal states and a timeline that drifts from reality are impossible. Field edits from the UI arrive as a `TaskPatch` with only the changed fields, so a stale copy can never overwrite status. |
| Days | `EpochDay` = days since the Gregorian date 1970-01-01 of the *wall-calendar* date | A stored day must not move when the user changes time zone or uses a non-Gregorian calendar; wall-clock times are applied with `date(bySettingHour:…)`, so 09:00 stays 09:00 on DST days. |
| Settings | One JSON document in the `settings` table, decoded key by key with defaults for anything missing | Adding a preference needs no migration, and settings saved by an older version keep every value the user set — a strict decoder would fail on the first missing key and silently reset them all. |
| Calendars | Read-only EventKit behind a `CalendarEventSource` protocol; events are fetched per visible range and never stored. A task made from an event stores only the occurrence id (`calendar_event_id`) | The calendar stays the source of truth for meetings, so there is nothing to sync or reconcile. Conflicts are computed per day by the pure `DayAgendaBuilder` (testable without EventKit), and `StaticCalendarSource` drives tests and screenshots. |
| Menu-bar presence | `MenuBarExtra(isInserted:)` + a single `Window` scene (not `WindowGroup`) | `isInserted` binds straight to a settings flag, so the status item follows the user's preference without extra state plumbing. `Window` guarantees exactly one main window, so `openWindow(id:)` from the status item always brings the existing one forward instead of risking a duplicate. |
| Quit-on-close | Explicit `NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed`, not the platform default | The default differs by app shape and is easy to get backwards; implementing it explicitly, driven by a settings flag, makes "stay running in the menu bar" a deliberate, testable choice rather than an accident of AppKit defaults. |
| Launch at login | `ServiceManagement.SMAppService.mainApp`, read fresh from the system rather than cached in `AppSettings` | The OS — not our database — is the source of truth for whether login-item registration is actually in effect (the user can revoke it in System Settings without Kynora knowing); storing a parallel boolean invites the two to disagree. |
| Cloud backup | Finished backups are copied into a folder that an installed cloud app syncs; no sign-in, no network code | No tokens to store and no app registration, and any provider with a folder works. The live database is never put there, because syncing an open SQLite file can corrupt it. Trade-off: Kynora knows the file reached the folder, not that it was uploaded. |
| Backup encryption | Optional password; PBKDF2 + AES-GCM (CryptoKit/CommonCrypto), password in the Keychain | Nobody else can read the copy, the cloud provider included. Trade-off: a forgotten password cannot be recovered. |
| Screenshots | ScreenCaptureKit, HEIC files plus a row per capture; off by default and always visible | Files keep the database small. The row outlives its image, so a report shows that one was deleted. |
| Progress email | The Mail app through AppleScript | Uses accounts already set up, so Kynora holds no mail password and opens no connection. Trade-off: needs Mail and macOS's Automation permission. |
| Global shortcut | Carbon `RegisterEventHotKey` | Needs no Accessibility permission and never sees other keystrokes. |
| Sample data | A fully separate `example.sqlite` file, chosen by a marker file read before any database opens (`DatabaseMode`), not rows mixed into the real database | An earlier version seeded demo rows directly into the user's own database and tracked them for later removal. That works, but any bug in the tracking leaves demo rows stranded in real data forever — which is exactly what happened once, by hand, before this existed. A separate file makes that class of bug structurally impossible: nothing ever reads or writes the real database while viewing examples. Trade-off: switching takes a relaunch. |

Module names dropped their old `Daylog` prefix (`DaylogDomain` → `Domain`, `DaylogPersistence` → `Persistence`, `DaylogServices` → `Services`, `DaylogUI` → `UI`): the folder already says which app it belongs to, and the short names read better in imports.

## 2. Module graph

```
Kynora (executable, @main)          composition root + DI container
  └── UI                            SwiftUI views + @Observable view models
        └── Services                notifications, export, backup, app coordinators
              ├── XLSXKit           OOXML/zip writer (pure, no deps)
              └── Persistence       SQLite repositories + migrations
                    └── Domain      entities, rules, engines, protocols (pure Swift)
```

Dependency rule: arrows point **inward only**. `Domain` imports nothing but `Foundation`.
Business logic never imports SwiftUI; views never touch SQL.

### Domain
Entities (`WorkTask`, `TaskCategory`, `WorkSession`, `TaskEvent`, `Note`, `DailyPlan`, `RecurrenceTemplate`, `Reminder`, `TaskAttachment`, `ChecklistItem`, `Habit`, `Project`, `ScreenCapture`, `AppSettings`), value objects (`Priority`, `TaskStatus`, `RecurrenceRule`, `EpochDay`, typed `Identifier<…>` IDs), repository **protocols** plus `PersistenceWriting`/`ChangeSet`, and the engines:

- `TaskLifecycle` (+ `TaskLifecycle+Planning`) — the task state machine: transition, reschedule, unplan.
- `TrashPolicy` — how long deleted tasks stay in the Trash (30 days).
- `DayAgendaBuilder` — merges a day's tasks and calendar events into one timeline and reports overlaps (task–event, event–event, task–task); declined, all-day and finished items never conflict, and a task created from an event never conflicts with it.
- `ConcurrencyPolicy` — how many tasks may run at once (`AppSettings.maxRunningTasks`, default 2, 1–5) and what starting one more requires. Exceeding it throws the typed `RunningLimitReached`, which carries the running tasks so the UI can ask which one to stop.
- `RecurrenceEngine` — occurrence math (DST/midnight safe, calendar injected).
- `WorkloadPlanner` — capacity, remaining time today, overload/conflict/deadline-risk warnings.
- `ScheduleLanePacker` — packs overlapping scheduled tasks into lanes for the day timeline.
- `TodayPlanBuilder` / `DailyReviewBuilder` — the Today Planning buckets (including the Backlog) and the end-of-day review.
- `DayGanttBuilder` — one `GanttRow` per task and meeting: the planned slot, the actual segments clipped to the day from work sessions (pauses are gaps, a running session reaches *now*), progress against the plan and, once completed, the variance (negative = faster).
- `VelocityCalculator` — average completed story points per working day over the recent past, and today's planned vs completed points.
- `ScheduleGapFinder` — free time between a day's busy intervals; powers the start-time suggestions and *Fit all into free time*.
- `RecommendationEngine` — historical pattern mining → recurrence suggestions.
- `TaskScheduler` — priority ordering + overdue/delay classification.
- `ReminderPolicy` — which reminders a task earns and when; minutes come from `AppSettings`.
- `AttentionBuilder` — the bell's entries, derived from the same moments as `ReminderPolicy`; nothing but snoozes is stored.
- `BackupSchedule` — when an automatic backup is due and which old copies may go.
- `ScreenshotPolicy` / `ProgressDigest` — when a screenshot may be taken, which go first, when a summary is due and what it says.
- `CalendarDiffer` / `MeetingLink` — what changed in the calendars since the last look; the video-call link of a meeting (known services only).
- `HabitCalculator` — streaks and completion of habits.
- `DayLoad` / `ActualEstimate` / `WorkInsights` / `WeeklyReview` — how full a day is, what similar work really took, patterns, and the week behind and ahead.
- `ProductivityAnalyzer` — daily/weekly/monthly statistics.
- `TaskSuggestionEngine` — infers category/priority/duration for Quick Add (whole-word keyword matching).
- `NaturalInputParser` — a list of `TokenRecognizer`s that read "tomorrow at 3pm", "!high", "~30m", "#category", "by friday", "every weekday" out of the title.

All engines are `struct`s that take `calendar` + `now` (or a `TimeSource`) — deterministic in tests.

### Persistence
`SQLiteDatabase` (actor owning one connection: WAL and `foreign_keys` verified on open, prepared-statement cache, bound parameters only, escaped LIKE patterns), `Migrator` (versioned, forward-only; each migration and its `user_version` bump in one transaction), one store per aggregate built on `TableMapping`, with batch lookups (`tasks(ids:)`, `sessions(taskIDs:)`, …).
`DatabaseStack` wires the stores and the `PersistenceWriting` implementation. `BackupService`: backup = `VACUUM INTO` snapshot; restore = validate a copy (`integrity_check`, schema version) and only then copy it into the live connection with `sqlite3_backup` (`AppEnvironment.restoreBackup` then reloads settings, reminders and recurring occurrences, so no relaunch is needed); JSON archive (version 2) export/import in one transaction. `LegacyDataMigration` moves data from the app's previous name (`DaylOk/daylok.sqlite`) on first launch.

### Services
Use cases: `ChecklistService`, `HabitService`, `ProjectService`, `InsightService`, `SearchService` (⌘K), `CalendarService` (calendar access, visible events, `agendas(in:)` per day), `TaskService` (capture, `addCalendarEvent`, `edit(TaskPatch)`, start/pause/complete with the running-task limit, notes, attachments), `PlanningService`, `RecurringService`, `CategoryService`, plus the read-only `TaskQueries` the UI uses. Infrastructure: `NotificationService` (UserNotifications, permission-tolerant; `RecordingNotificationService` for tests), `ReminderScheduler`, `NotificationResponder` (clicks and buttons), `AttentionService`, `OverdueMonitor`, `AutoBackupService` (`.kynorabackup` folders), `CloudBackupService` and `BackupCipher` (the extra copy, §3.1), `ScreenshotService` (§3.2), `CalendarInbox` (new, moved and cancelled events for the bell), `ExportService` + `ReportWorkbookBuilder` (report model → XLSXKit workbook, fixed `en_US_POSIX`/Gregorian formatting so the same data gives the same bytes), `AnalyticsService`, `AttachmentService` (files behind `TaskAttachment` rows), `ScreenshotCaptureService` (`/usr/sbin/screencapture -i`), `EventKitCalendarSource` / `StaticCalendarSource`, `LoginItemService`, `DatabaseMode`, `DemoData`. `AppEnvironment` is the DI container: it builds every service once (`.live()` / `.inMemory()`); the repositories themselves (`stack`) are `internal`, so the UI cannot reach them. Services depend on protocols (`NotificationDelivering`, `ReminderPlanning`, `AttachmentStoring`, `OverdueNotifying`).

### UI
One folder per feature. A single `@MainActor @Observable` `AppModel` is shared by the main window and the menu bar; it is composed of `Router` (destination, selection, sheets), `ErrorPresenter`, `RunningClock` and `MainWindowActivator`. Mutations go through `app.perform { … }` (logs, shows errors, bumps `dataVersion`); task actions use `TaskCommand` + `app.run(_:on:)`; screens reload with `.task(id:)`. Feature screens with real state have small `@Observable` models that read through `environment.queries` and the services. Shared components: `TaskList`, `TaskRow`, `TaskContextMenu`, `Card`, `GanttChartView`, `WorkloadMeter`; colours come from `Theme`.

## 3. Database schema (SQLite, `user_version` migrations)

Abridged from `Persistence/SQLite/Migrations.swift` (the source of truth):

```sql
-- v1
categories(id TEXT PK, name TEXT NOT NULL UNIQUE COLLATE NOCASE, color_hex TEXT, symbol TEXT,
           sort_order INT, is_archived INT, created_at REAL)

recurrence_templates(id TEXT PK, title TEXT, details TEXT,
                     category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
                     priority INT, estimated_minutes INT, rule TEXT,      -- JSON
                     scheduled_start_minutes INT, is_active INT, source TEXT,
                     last_generated_day INT, created_at REAL)

tasks(id TEXT PK, title TEXT NOT NULL, details TEXT,
      category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
      category_name_snapshot TEXT,          -- history survives category deletion
      priority INT, status TEXT,
      planned_day INT,                      -- EpochDay
      scheduled_start_minutes INT,          -- wall-clock minutes from midnight
      due_at REAL, estimated_minutes INT, completion_percent INT,
      recurrence_rule TEXT,                 -- JSON
      template_id TEXT REFERENCES recurrence_templates(id) ON DELETE SET NULL,
      occurrence_key TEXT,                  -- UNIQUE(template_id, occurrence_key) → no duplicates
      plan_order INT, carried_over_count INT, delay_reason TEXT,
      created_at REAL, updated_at REAL, completed_at REAL, cancelled_at REAL)

work_sessions(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
              started_at REAL, ended_at REAL, note TEXT)     -- ended_at NULL = running

task_events(id TEXT PK, task_id TEXT, kind TEXT, at REAL,
            from_status TEXT, to_status TEXT, detail TEXT)   -- append-only timeline

notes(id TEXT PK, task_id TEXT, day INT, kind TEXT, body TEXT, created_at REAL)

daily_plans(day INT PK, capacity_minutes INT, confirmed_at REAL,
            reviewed_at REAL, summary TEXT, blockers TEXT)

daily_plan_items(day INT, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
                 order_index INT, planned_minutes INT,
                 PRIMARY KEY(day, task_id))      -- currently unused; order lives in tasks.plan_order

recommendation_decisions(signature TEXT PK, decision TEXT, decided_at REAL)

reminders(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
          fire_at REAL, kind TEXT, delivered_at REAL)   -- delivered overdue nudges are kept so they never repeat

settings(key TEXT PK, value TEXT)

-- v2
attachments(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
            kind TEXT, display_name TEXT, stored_name TEXT,
            byte_size INT, created_at REAL)

-- v3
CREATE INDEX idx_sessions_running ON work_sessions(started_at) WHERE ended_at IS NULL;

-- v4  (Trash)
ALTER TABLE tasks ADD COLUMN deleted_at REAL;   -- NULL = live task
CREATE INDEX idx_tasks_deleted ON tasks(deleted_at) WHERE deleted_at IS NOT NULL;

-- v5  (calendar link)
ALTER TABLE tasks ADD COLUMN calendar_event_id TEXT;   -- CalendarEvent.id of the occurrence it came from
CREATE INDEX idx_tasks_calendar_event ON tasks(calendar_event_id) WHERE calendar_event_id IS NOT NULL;

-- v6  (story points)
ALTER TABLE tasks ADD COLUMN points INTEGER;

-- v7  (per-day working hours; NULL = the settings' hours)
ALTER TABLE daily_plans ADD COLUMN workday_start INTEGER;
ALTER TABLE daily_plans ADD COLUMN workday_end INTEGER;
ALTER TABLE daily_plans ADD COLUMN overtime_minutes INTEGER;

-- v8  (calendar inbox: what the last look saw; titles are never stored)
calendar_events_seen(id TEXT PK, series_id TEXT, calendar_id TEXT, start_at REAL, end_at REAL,
                     change TEXT, previous_start_at REAL, changed_at REAL)
calendars_known(id TEXT PK, added_at REAL)

-- v9
checklist_items(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
                title TEXT, position INT, created_at REAL, done_at REAL)

-- v10
habits(id TEXT PK, title TEXT, symbol TEXT, color_hex TEXT, schedule TEXT,
       position INT, start_day INT, archived_at REAL)
habit_checks(habit_id TEXT REFERENCES habits(id) ON DELETE CASCADE, day INT, PRIMARY KEY(habit_id, day))

-- v11
projects(id TEXT PK, title TEXT, details TEXT, color_hex TEXT, target_day INT, created_at REAL, archived_at REAL)
ALTER TABLE tasks ADD COLUMN project_id TEXT REFERENCES projects(id) ON DELETE SET NULL;

-- v12  (records only; the images are files)
screen_captures(id TEXT PK, taken_at REAL, day INT, task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
                file_name TEXT, byte_size INT, is_unchanged INT, deleted_at REAL, sent_at REAL)
```
`day`/`planned_day` columns are `EpochDay` integers (Gregorian wall-calendar date) → stable when the time zone or calendar changes.
Indices: `tasks(planned_day)`, `tasks(status)`, `tasks(due_at)`, `tasks(category_id)`, `tasks(updated_at)`,
`work_sessions(task_id)`, `work_sessions(started_at)`, running sessions (v3), `task_events(task_id, at)`, `task_events(at)`,
`notes(task_id)`, `notes(day)`, `reminders(fire_at)`, `reminders(task_id)`, `attachments(task_id)`.

`attachments` is metadata only — `stored_name` names a file under
`<Application Support>/Kynora/Attachments/<task_id>/`, written and read by
`AttachmentService` (Services), never by SQL. Keeping the bytes off the
database means a 20 MB screenshot doesn't inflate a SQLite backup the way an
embedded BLOB would, and the two can be reasoned about separately: a row with
no file is a dangling reference the service already treats as "not there";
a file with no row is reclaimed the next time its task is deleted.

**Integrity rules**
- Deleting a category never deletes tasks (`ON DELETE SET NULL` + name snapshot).
- Deleting a recurrence template never deletes generated tasks.
- `task_events` is append-only; nothing in the app deletes from it.
- Rescheduling writes a `rescheduled` event, never rewrites history.
- Deleting a project never deletes its tasks (`ON DELETE SET NULL`); deleting a habit deletes its checks.
- Deleting a screenshot, by hand or by age, removes the file but keeps its row (`deleted_at` is set only when the user did it).
- Restoring or importing data never turns screenshots on: that is agreed to on each Mac.
- `UNIQUE(template_id, occurrence_key)` makes recurring generation idempotent.
- Deleting a task moves it to the Trash (`deleted_at` set): every query leaves it out (`TaskQuery.trash`, and sessions/events/notes of trashed tasks via `liveTasksOnly`), it cannot be changed until restored, and recurring generation does not recreate a trashed occurrence. After `TrashPolicy.retentionDays` (30) it is purged at launch.
- Deleting a task *permanently* (from the Trash) is the one exception to "nothing is really deleted": it
  cascades its sessions and attachment rows, and `TaskService.delete` removes
  the attachment *files* too — a task's attachments have no meaning without
  the task, unlike a category name or a recurring rule's history. Its OS
  notifications are cancelled *before* the delete, because the cascade removes
  the reminder rows that name them.

### 3.1 Backups

| Form | Contents | Restore |
|---|---|---|
| `.kynorabackup`, complete | `kynora.sqlite`, `Attachments/`, `manifest.json` | replaces the database, adds attachment files |
| `.kynorabackup`, partial (`isPartial` in the manifest) | `archive.json` (chosen parts and months; open tasks always), `Attachments/` | merged like a JSON archive, removes nothing |
| `.kynoraencrypted` | either of the above, zipped and encrypted | asks for the password, then as above |

The encrypted file is `KYNORAENC1`, a length-prefixed JSON header (manifest,
salt, rounds) and length-prefixed AES-256-GCM pieces of up to 4 MB. The key is
PBKDF2-HMAC-SHA256 with 600,000 rounds. The header, the piece number and a
"last piece" flag are authenticated, so pieces cannot be changed, reordered or
cut off unnoticed. The header stays readable so that old copies can be found
and removed without the password; it reveals only when and how the copy was made.

Every copy is built in a temporary folder, moved into place when complete, and
only then may older *automatic* copies go (`BackupSchedule`); the newest always
stays. A failed cloud copy never affects the local backup. Screenshots are not
part of any backup.

### 3.2 Screenshots

Every half minute `ScreenshotService.runIfDue` checks, in order: turned on, not
on a focus break, interval passed, inside the agreed hours and not paused, macOS
permission, screen unlocked, a task running. After the capture it checks again,
because the user may have paused or locked meanwhile. Excluded apps are left out
by ScreenCaptureKit itself. `ImageShrinker` writes HEIC of about 150 KB at most;
a screen that did not change is recorded without an image. Then come the
notification and the clean-up by age and space, oldest first. While the feature
is on, the menu bar item is always shown.

`ProgressDigest` builds the optional email. Time without a running task appears
there only as text. The Excel report gets a *Screenshots* sheet with small JPEGs.

## 4. Navigation

```
Sidebar                  Shortcut
 Dashboard               ⌘1
 Backlog                   ⌘2
 Today                   ⌘3   (plan prompt until today's plan is confirmed, then the workload)
 Upcoming (calendar)     ⌘4
 Recurring               ⌘5
 Reports & Analytics     ⌘6
 Trash                   ⌘7   (a tab of Backlog)
 Habits                  ⌘8
 Projects                ⌘9
Today Planning           sheet — from Today, Dashboard, or any "move to today"
 Settings                ⌘,
Quick Add                ⌘N   (from any app: ⌃⌥N, adjustable)
Search tasks and notes   ⌘K
Weekly Review            ⇧⌘W
Daily Review             ⇧⌘R
Export (opens Reports)   ⌘E
Close task detail        Esc
Menu bar status item     Working-on tasks, today's queue, Quick Add,
                         Open Kynora, Daily Review, Settings, Quit (⌘Q)
```
`NavigationSplitView` with the sidebar and the selected screen; selecting a
task opens a fixed-width (360 pt) detail panel beside the screen (`taskDetailPanel()`),
recreated per task so drafts never carry over. Start/pause/complete live on
each row, in the context menu and in the detail panel, all through `TaskCommand`.
The menu bar status item is a second, independent entry point into the same
`AppModel`/`AppEnvironment` — see `MenuBarContentView` — so it never drifts
out of sync with the window; errors raised there are shown even when the
window is closed.

Work notes live where the work is: each task's detail panel has its own
progress-note thread and activity timeline (`TaskDetailView`). There is
deliberately no separate top-level "notes" page aggregating everything —
a note with no task is a daily summary or blocker, and those already have a
home in the Daily Review.

## 5. Core user workflows

1. **Capture (seconds):** ⌘N → type title → engine suggests category/priority/duration/recurrence from history and from natural-language tokens in the title → ⏎. Task lands in Backlog.
2. **Today Planning (sheet):** from Today (or automatically when a task is moved into today) → review buckets on the left (carried over & ongoing from earlier days, due today, high priority, recurring, Backlog, upcoming deadlines, recommendations) → add with one click → on the right, today's Gantt shows tasks *and* calendar meetings; each planned task gets a start time from the free slots that fit (`ScheduleGapFinder`, around `DayAgenda.busyIntervals`) or *Fit all into free time*, a duration, and its place in the order → overlaps and the workload meter warn as you go → Confirm Plan. A live "time left today" figure (`WorkloadPlanner.remainingCapacity`) sits in the header.
3. **Execution:** once the plan is confirmed, the Today screen becomes the workload: the list in priority & plan order, and the day as a Gantt chart (`GanttChartView`) with one row per task and meeting — the plan as an outline, the actual as solid segments built only from Start/Pause/Complete (nothing can be dragged, so plan vs actual stays honest), overlapping plans flagged on their rows. Start/Pause/Resume accumulates `work_sessions` (two tasks at once by default, configurable in Settings; starting one more asks which one to stop) → progress notes and file/screenshot attachments append to the task → Complete (always explicit, never automatic), after which the row shows how much faster or slower it was than planned.
4. **Reminders:** every planned task is given reminders by `ReminderPolicy` (critical gets start + pre-deadline + overdue; low gets deadline only), scheduled through `UNUserNotificationCenter`.
5. **Daily review:** end of day → completed/incomplete/delayed, planned vs actual, blockers, delay reasons, one-click carry-over to tomorrow (preserving history and incrementing `carried_over_count`).
6. **Report:** Reports → pick range → Export .xlsx → 4 sheets incl. Gantt, plus Screenshots when there are any.

## 6. Milestones

| Phase | Deliverable | Status |
|---|---|---|
| 1 | Architecture, domain model, SQLite + migrations, app shell | ✅ |
| 2 | Quick Add, categories, task detail, search/filter | ✅ |
| 3 | Morning planning, priorities, workload, recurrence recommendations | ✅ |
| 4 | Execution tracking, work notes, timeline, daily review | ✅ |
| 5 | Notifications, reminder scheduling, overdue monitor | ✅ |
| 6 | Dashboard, analytics, Excel export + Gantt | ✅ |
| 7 | Tests, packaging, icon, docs | ✅ |
| 8 | Rebrand to DaylOk, menu bar status item, background/login-item settings | ✅ |
| 9 | Today Planning (renamed from Morning Planning, now live all day with a time-remaining check), notes folded into the task detail | ✅ |
| 10 | Today renamed to Workload with a Gantt-style day timeline (lane-packed schedule conflicts), task attachments (files + screenshots) | ✅ |
| 11 | Sample data moved to a fully separate, switchable example database instead of rows mixed into the real one | ✅ |
| 12 | Rebrand to Kynora ("Track Your Day. Grow Every Day."); data folder moved from `DaylOk/` on first launch (`LegacyDataMigration`) | ✅ |
| 13 | Trash: delete moves a task to the Trash (undo banner, restore, delete permanently, empty, 30-day expiry); schema v4 | ✅ |
| 14 | Upcoming as a month calendar; read-only calendar sync (EventKit) with invitations, per-day conflicts and "Add as task"; schema v5 | ✅ |
| 15 | Today Planning and Workload merged into **Today** (workload only once the day is planned); Today Planning becomes a sheet with a Gantt of tasks + meetings and free-slot time picking, opened automatically when a task moves into today | ✅ |
| 16 | Gantt redesigned to one row per task with plan vs actual bars (actual only from Start/Pause/Complete), progress %, finished faster/slower; story points and velocity; schema v6 | ✅ |
| 17 | Upcoming as one calendar with a right-hand day/task panel; Today in two tabs (plan, Gantt); Gantt fills its area and widens its axis; per-day working hours with up to 2h overtime; schema v7 | ✅ |
| 18 | Reminder settings, notification buttons, the bell, start at login, automatic local backup, clean-up and reset | ✅ |
| 19 | Calendar inbox, meeting reminders, quiet time and pausing (v8); bulk actions in Backlog; bell at the far right of the title bar | ✅ |
| 20 | Checklists (v9), habits (v10), projects (v11), focus sessions, global Quick Add, ⌘K search, insights, day loads, drag and drop, weekly review, appearance setting | ✅ |
| 21 | Periodic screenshots with reports and progress email (v12); cloud backup copy with optional encryption; the "K" icon | ✅ |

## 7. Testing strategy

| Layer | How it is covered |
|---|---|
| Engines (recurrence, workload, priority, mining, parser) | Pure unit tests with an injected fixed clock and a DST-bearing calendar (`Europe/Berlin`). |
| Persistence | Real SQLite (in-memory and on-disk): round-trips, query building, cascade rules, migrations (including a migration failing mid-way), restart durability, backup/restore (including rejecting a non-SQLite file), archive round-trip and atomic import, LIKE escaping, the legacy DaylOk data move. |
| Services | End-to-end journeys over the real database with a hand-driven clock and a recording notification double: running-task limit under concurrent starts, notifications cancelled on delete, overdue nudges sent once, atomic plan confirmation. |
| Export | Workbook structure, cell values and individual Gantt cells; plus container-level checks (ZIP signature, XML escaping, Excel date serials, NaN cells, long text, formula quoting) and byte-identical output across locales and calendars. |
| UI | No XCUITest exists without Xcode. Critical workflows are covered at the view-model/service layer, and `KYNORA_SNAPSHOT_DIR` drives the real app through every screen and captures each one — a render-and-load check of the whole UI. |

Edge cases with dedicated tests: tasks crossing midnight, daylight-saving
transitions (wall-clock times on DST days), the same day number in every time zone and calendar, month-end clamping for monthly rules, duplicate-free recurring
generation, overdue reclassification, carry-over history, multiple work
sessions on one task, settings propagation, application restart, and both
empty and large (720-task) exports.
