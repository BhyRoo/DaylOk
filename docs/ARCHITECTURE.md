# DaylOk — Architecture

> Personal work management system for macOS.
> "Recording a task should take seconds; planning and tracking happen naturally through the day."

## 1. Technical decisions & trade-offs

| Decision | Choice | Rationale / trade-off |
|---|---|---|
| UI | SwiftUI + AppKit bridges | Native look, low memory. AppKit only for window/menu/status-item details SwiftUI can't do. |
| Persistence | **SQLite3 (libsqlite3) behind repository protocols** | SwiftData's `@Model` macro plugin is not present in the Command Line Tools toolchain (no Xcode on this machine) — verified blocker. SQLite is also lighter (no CoreData stack), gives explicit, testable migrations and predictable query cost. Trade-off: we hand-write mapping code; mitigated by a small `SQL` helper layer and row-mapper per entity. |
| Project format | SwiftPM package + packaging script producing `DaylOk.app` | No Xcode available. Trade-off: no XCUITest; critical workflows are covered by headless integration tests that drive the real view models + real database. |
| Concurrency | Swift 6 strict concurrency. Domain = `Sendable` value types. Persistence = one serial actor owning the SQLite handle. | No data races by construction; SQLite handle never crosses threads. |
| Observability | `os.Logger` structured logging per subsystem | Zero-cost when disabled, visible in Console.app. |
| `@State` | `@ViewState`, a wrapper over SwiftUI's `State` property wrapper | In the macOS 26 SDK `@State` is a **macro** whose `SwiftUIMacros` plugin ships only with Xcode. The underlying `State` property wrapper is still in the SDK and SwiftUI traverses nested `DynamicProperty` members, so the wrapper behaves identically. Renaming it back to `@State` in Xcode is a pure find-and-replace. |
| Excel export | Own `XLSXKit` (OOXML writer: zip + deflate via `Compression`, CRC32) | No third-party dependency, no network fetch, full control of styles/conditional formatting needed for the Gantt sheet. Trade-off: we implement only the OOXML subset we need. |
| Gantt in Excel | Cell-matrix Gantt (one column per day) + styles + conditional formatting + frozen panes | Renders in Excel/Numbers/LibreOffice with no chart runtime, stays editable by hand. Trade-off: not a native Excel "chart object" — but Excel has no built-in Gantt chart type anyway; this is the standard professional approach. |
| Overdue detection | Derived at read time from `dueAt`/`plannedDate` vs now, never a stored status | A stored flag goes stale while the app sleeps. Delay *reasons* and state transitions are stored. |
| Menu-bar presence | `MenuBarExtra(isInserted:)` + a single `Window` scene (not `WindowGroup`) | `isInserted` binds straight to a settings flag, so the status item follows the user's preference without extra state plumbing. `Window` guarantees exactly one main window, so `openWindow(id:)` from the status item always brings the existing one forward instead of risking a duplicate. |
| Quit-on-close | Explicit `NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed`, not the platform default | The default differs by app shape and is easy to get backwards; implementing it explicitly, driven by a settings flag, makes "stay running in the menu bar" a deliberate, testable choice rather than an accident of AppKit defaults. |
| Launch at login | `ServiceManagement.SMAppService.mainApp`, read fresh from the system rather than cached in `AppSettings` | The OS — not our database — is the source of truth for whether login-item registration is actually in effect (the user can revoke it in System Settings without DaylOk knowing); storing a parallel boolean invites the two to disagree. |
| Sample data | A fully separate `example.sqlite` file, chosen by a marker file read before any database opens (`DatabaseMode`), not rows mixed into the real database | An earlier version seeded demo rows directly into the user's own database and tracked them for later removal. That works, but any bug in the tracking leaves demo rows stranded in real data forever — which is exactly what happened once, by hand, before this existed. A separate file makes that class of bug structurally impossible: nothing ever reads or writes the real database while viewing examples. Trade-off: switching takes a relaunch, the same as restoring a backup. |

Module names dropped their old `Daylog` prefix (`DaylogDomain` → `Domain`, `DaylogPersistence` → `Persistence`, `DaylogServices` → `Services`, `DaylogUI` → `UI`): the folder already says which app it belongs to, and the short names read better in imports.

## 2. Module graph

```
DaylOk (executable, @main)          composition root + DI container
  └── UI                            SwiftUI views + @Observable view models
        └── Services                notifications, export, backup, app coordinators
              ├── XLSXKit           OOXML/zip writer (pure, no deps)
              └── Persistence       SQLite repositories + migrations
                    └── Domain      entities, rules, engines, protocols (pure Swift)
```

Dependency rule: arrows point **inward only**. `Domain` imports nothing but `Foundation`.
Business logic never imports SwiftUI; views never touch SQL.

### Domain
Entities (`WorkTask`, `Category`, `WorkSession`, `TaskEvent`, `Note`, `DailyPlan`, `RecurrenceTemplate`, `Reminder`), value objects (`Priority`, `TaskStatus`, `RecurrenceRule`, `Workload`), repository **protocols**, and the engines:

- `RecurrenceEngine` — occurrence math (DST/midnight safe, calendar injected).
- `WorkloadPlanner` — capacity, overload/conflict/deadline-risk warnings.
- `RecommendationEngine` — historical pattern mining → recurrence suggestions.
- `TaskScheduler` — priority ordering + overdue/delay classification.
- `ReminderPolicy` — which reminders a task earns, per priority.
- `ProductivityAnalyzer` — daily/weekly/monthly statistics.
- `TaskSuggestionEngine` — infers type/priority/duration for Quick Add.
- `NaturalInputParser` — parses "tomorrow 3pm", "!!", "~30m", "every weekday" out of the title.

All engines are `struct`s with injected `TimeSource` (now + calendar) — deterministic in tests.

### Persistence
`SQLiteDatabase` (serial actor) + `Migrator` (versioned, forward-only) + one repository per aggregate.
`BackupService` (file-level snapshot + restore), `ArchiveCodec` (JSON export/import).

### Services
`NotificationService` (UserNotifications, permission-tolerant), `ReminderScheduler`, `OverdueMonitor`,
`ExportService` (report model → XLSXKit workbook), `AttachmentService` (files behind `TaskAttachment`
rows), `ScreenshotCaptureService` (`/usr/sbin/screencapture -i`), `AppEnvironment` (DI container).

### UI
One folder per feature; every screen has a `@Observable` view model that depends only on domain protocols.

## 3. Database schema (SQLite, `user_version` migrations)

```sql
categories(id TEXT PK, name TEXT UNIQUE NOT NULL, color_hex TEXT, symbol TEXT,
           sort_order INT, is_archived INT, created_at REAL)

tasks(id TEXT PK, title TEXT NOT NULL, details TEXT,
      category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
      category_name_snapshot TEXT,          -- history survives category deletion
      priority INT, status TEXT,
      planned_date REAL, scheduled_start REAL, due_at REAL,
      estimated_minutes INT, completion_percent INT,
      recurrence_rule TEXT,                 -- JSON
      template_id TEXT REFERENCES recurrence_templates(id) ON DELETE SET NULL,
      occurrence_key TEXT,                  -- UNIQUE(template_id, occurrence_key) → no duplicates
      plan_order INT, carried_over_count INT, delay_reason TEXT,
      created_at REAL, updated_at REAL, completed_at REAL, cancelled_at REAL)

work_sessions(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
              started_at REAL, ended_at REAL, seconds INT, note TEXT)

task_events(id TEXT PK, task_id TEXT, kind TEXT, at REAL,
            from_status TEXT, to_status TEXT, payload TEXT)   -- append-only timeline

notes(id TEXT PK, task_id TEXT, day INT, kind TEXT, body TEXT, created_at REAL)

daily_plans(day INT PK, capacity_minutes INT, confirmed_at REAL,
            reviewed_at REAL, summary TEXT, blockers TEXT)

daily_plan_items(day INT, task_id TEXT, order_index INT, planned_minutes INT,
                 PRIMARY KEY(day, task_id))

recurrence_templates(id TEXT PK, title TEXT, category_id TEXT, priority INT,
                     estimated_minutes INT, rule TEXT, is_active INT,
                     source TEXT, last_generated_day INT, created_at REAL)

recommendation_decisions(signature TEXT PK, decision TEXT, decided_at REAL)

reminders(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
          fire_at REAL, kind TEXT, delivered_at REAL)

settings(key TEXT PK, value TEXT)

-- v2
attachments(id TEXT PK, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
            kind TEXT, display_name TEXT, stored_name TEXT,
            byte_size INT, created_at REAL)
```
`day` columns are epoch-day integers in the user's calendar → timezone-stable day bucketing.
Indices: `tasks(planned_date)`, `tasks(status)`, `tasks(due_at)`, `tasks(template_id)`,
`work_sessions(task_id)`, `task_events(task_id, at)`, `notes(day)`, `reminders(fire_at)`,
`attachments(task_id)`.

`attachments` is metadata only — `stored_name` names a file under
`<Application Support>/DaylOk/Attachments/<task_id>/`, written and read by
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
- `UNIQUE(template_id, occurrence_key)` makes recurring generation idempotent.
- Deleting a task is the one exception to "nothing is really deleted": it
  cascades its sessions and attachment rows, and `TaskService.delete` removes
  the attachment *files* too — a task's attachments have no meaning without
  the task, unlike a category name or a recurring rule's history.

## 4. Navigation

```
Sidebar                  Shortcut
 Dashboard               ⌘1
 Inbox                   ⌘2
 Today Planning          ⌘3
 Workload                ⌘4
 Upcoming                ⌘5
 Recurring               ⌘6
 Reports & Analytics     ⌘7
 Settings                ⌘,
Quick Add (anywhere)     ⌘N
Search / filter          ⌘F
Start/Pause timer        ⌘⏎ on selection
Complete task            ⌘D
Export                   ⌘E
Menu bar status item     Working-on task, today's queue, Quick Add,
                         Open DaylOk, Daily Review, Settings, Quit
```
Three-column `NavigationSplitView`: sidebar → list → detail inspector.
The menu bar status item is a second, independent entry point into the same
`AppModel`/`AppEnvironment` — see `MenuBarContentView` — so it never drifts
out of sync with the window.

Work notes live where the work is: each task's detail inspector has its own
progress-note thread and activity timeline (`TaskDetailView`). There is
deliberately no separate top-level "notes" page aggregating everything —
a note with no task is a daily summary or blocker, and those already have a
home in the Daily Review.

## 5. Core user workflows

1. **Capture (seconds):** ⌘N → type title → engine suggests category/priority/duration/recurrence from history and from natural-language tokens in the title → ⏎. Task lands in Inbox.
2. **Today Planning:** open Today Planning → six review buckets (yesterday's incomplete, due today, high priority, recurring due, upcoming deadlines, recommendations) → add with one click → reorder → workload meter warns on overload/conflict/deadline risk → Confirm Plan. Stays useful after the morning: once the workday is under way, a live "time left today" card (`WorkloadPlanner.remainingCapacity`) tracks what's left of the clock against what's still open, and flags the tasks that realistically won't make it in.
3. **Execution:** the Workload screen orders the list by priority & plan order and draws today's scheduled tasks as a Gantt-style timeline (`DayTimelineView`) — overlapping times are packed into separate lanes and flagged, the same conflict a `PlanWarning.scheduleConflict` already calls out in text. Start/Pause/Resume accumulates `work_sessions` → progress notes and file/screenshot attachments append to the task → Complete (always explicit, never automatic).
4. **Reminders:** every planned task is given reminders by `ReminderPolicy` (critical gets start + pre-deadline + overdue; low gets deadline only), scheduled through `UNUserNotificationCenter`.
5. **Daily review:** end of day → completed/incomplete/delayed, planned vs actual, blockers, delay reasons, one-click carry-over to tomorrow (preserving history and incrementing `carried_over_count`).
6. **Report:** Reports → pick range → Export .xlsx → 4 sheets incl. Gantt.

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

## 7. Testing strategy

| Layer | How it is covered |
|---|---|
| Engines (recurrence, workload, priority, mining, parser) | Pure unit tests with an injected fixed clock and a DST-bearing calendar (`Europe/Berlin`). |
| Persistence | Real SQLite (in-memory and on-disk): round-trips, query building, cascade rules, migrations, restart durability, archive import/export. |
| Services | End-to-end journeys over the real database with a hand-driven clock and a recording notification double. |
| Export | Workbook structure, cell values and individual Gantt cells; plus container-level checks (ZIP signature, XML escaping, Excel date serials). |
| UI | No XCUITest exists without Xcode. Critical workflows are covered at the view-model/service layer, and `DAYLOK_SNAPSHOT_DIR` drives the real app through every screen and captures each one — a render-and-load check of the whole UI. |

Edge cases with dedicated tests: tasks crossing midnight, daylight-saving
transitions, month-end clamping for monthly rules, duplicate-free recurring
generation, overdue reclassification, carry-over history, multiple work
sessions on one task, settings propagation, application restart, and both
empty and large (720-task) exports.
