# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Kynora is a native macOS 15+ day-planning app (SwiftUI, SwiftPM, Swift 6.2 strict concurrency, local SQLite, no third-party dependencies). This machine has only the Command Line Tools — there is no Xcode, so no `.xcodeproj`, asset catalogs or String Catalog pipeline.

## Commands

```bash
swift build                                  # build everything
./Scripts/test.sh                            # full test suite (swift-testing)
./Scripts/test.sh --filter EpochDayTests     # one suite or test (args pass through to `swift test`)
swift run Kynora                             # run unbundled: no icon, no notifications
./Scripts/package.sh                         # build/Kynora.app (release, ad-hoc signed; needed for notifications)
```

- **Always use `Scripts/test.sh`, not plain `swift test`**: without Xcode the swift-testing macro plugin path must be passed explicitly, and plain `swift test` fails with "plugin for module 'TestingMacros' not found".
- There is no linter/formatter configured.
- Debug entry points via env vars on the app binary: `KYNORA_SNAPSHOT_DIR=build/snapshots` (seeds a temp demo DB, renders every screen to PNG, quits — the way to "see" the UI without Xcode), `KYNORA_SNAPSHOT_EMPTY`, `KYNORA_NOTIFICATION_SELFTEST=1` (end-to-end notification check; needs the packaged bundle).
- `git commit` is GPG-signed in this user's config and prompts for a passphrase; don't create commits in scratch copies without `-c commit.gpgsign=false`.

## Architecture

Module graph (dependencies point inward only):

```
Kynora (executable, composition root)
  └── UI            SwiftUI views + @Observable models
        └── Services     use cases, notifications, export, AppEnvironment (DI)
              ├── XLSXKit      dependency-free ZIP + OOXML writer
              └── Persistence  SQLite actor, migrations, stores, backup
                    └── Domain     entities, engines, repository protocols (Foundation only)
```

Module names have no `Daylog` prefix (renamed from `DaylogDomain` etc.). The product is **Kynora** — tagline "Track Your Day. Grow Every Day.", a daily activity & progress tracker; brand voice is premium, minimal, positive and productive. It was previously called DaylOk: bundle id is now `com.kynora.app`, data lives in `~/Library/Application Support/Kynora/kynora.sqlite`, and `LegacyDataMigration` (Persistence) moves an old `DaylOk/daylok.sqlite` folder there once at launch — keep the legacy names in that file only.

Key cross-cutting ideas that span several files:

- **Functional core, imperative shell.** Domain engines are pure `Sendable` structs that take `calendar` + `now` (or a `TimeSource`) and never call `Date()`. `TaskLifecycle` is the state machine (`TaskStatus.allowedTransitions`): it returns a `TaskMutation` (new task + events + session start/stop) instead of writing anything. Every status change must go through it (`transition`, `reschedule`, `unplan` in `TaskLifecycle+Planning.swift`).
- **One write path (Unit of Work).** Services persist through `PersistenceWriting.commit(_ changes: ChangeSet)`, which `DatabaseStack`'s writer executes as a single SQLite transaction. `ChangeSet` can carry `preconditions` (e.g. `.openSessionsAtMost(n)`) checked inside the same transaction — that is how the running-task limit (`ConcurrencyPolicy`, from `AppSettings.maxRunningTasks`, default 2) is enforced race-free. The labelled `commit(tasks:events:…)` / `apply(...)` forms are conveniences that build a `ChangeSet`. Repository `save`/`delete` methods exist, but multi-row changes belong in a `ChangeSet`.
- **Task edits** go through `TaskService.edit(id, TaskPatch)` (only changed fields; priority/day changes routed via the lifecycle). `update(_ task:)` is deprecated — a whole-task save from a stale UI copy can overwrite status.
- **Days are `EpochDay` integers** = days since Gregorian 1970-01-01 of the *wall-calendar date*, independent of time zone and calendar system (`Calendar.epochDay(for:)` / `date(from:)` in `Domain/Support/TimeSource.swift`). Wall-clock times use `date(day:minutesFromMidnight:)` (DST-correct). Never do day math with raw seconds.
- **Persistence**: `SQLiteDatabase` is an actor owning one connection (WAL, `foreign_keys` verified on open, prepared-statement cache). Stores conform to the generic `TableMapping` (`Persistence/SQLite/TableMapping.swift`) for upsert SQL and row decoding; values are always bound (`SQLValue`), LIKE patterns escaped via `LikePattern`. Repositories expose batch lookups (`tasks(ids:)`, `sessions(taskIDs:)`, …) — use them instead of per-row loops.
- **Migrations** (`Persistence/SQLite/Migrations.swift`) are forward-only, keyed on `PRAGMA user_version`, each applied atomically with its version bump. Add a new `Migration` to `Migrator.all`; never edit a shipped one. Tests assert `latestVersion`.
- **Integrity rules** (see `docs/ARCHITECTURE.md` §3): deleting a category keeps tasks (`ON DELETE SET NULL` + name snapshot); `task_events` is append-only; recurring generation is idempotent via `UNIQUE(template_id, occurrence_key)`; deleting a task cascades sessions/reminders/attachment rows, so cancel OS notifications *before* deleting.
- **DI**: `AppEnvironment` (Services) builds every service once (`.live(...)` or `.inMemory()` for tests). The UI must not touch `environment.stack` (it is `internal`); reads go through `environment.queries` (`Services/Queries/TaskQueries.swift`) or service methods. Services depend on protocols (`NotificationDelivering`, `ReminderPlanning`, `AttachmentStoring`, `OverdueNotifying`) so tests can substitute doubles such as `RecordingNotificationService`.
- **UI**: a single `@MainActor @Observable AppModel` injected with `.environment(app)` into the main `Window` and the `MenuBarExtra`, composed of `Router` (destination/selection/sheets), `ErrorPresenter`, `RunningClock` and `MainWindowActivator` (`UI/AppState/`). Mutations go through `app.perform { … }` (logs, surfaces errors, bumps `dataVersion`); screens reload with `.task(id: app.dataVersion)`. Task actions use `TaskCommand` + `app.run(_:on:)` rather than re-implementing start/pause/complete in each view. A task must be started before it can be completed (`TaskStatus.allowedTransitions`, `hasStarted`); which buttons a task shows comes only from `TaskCommand.actions(for:)` (Start → Pause/Resume + Complete → Reopen) and `CompletionToggle` — never offer Start and Complete together. Colours come from `Theme`; reusable lists use `TaskList`.
- **Export**: `ExportService` snapshots a `ReportData`, and `ReportWorkbookBuilder` turns it into an XLSXKit workbook deterministically (fixed `en_US_POSIX`/Gregorian formatting in `ReportFormatting.swift`, so the same data gives the same bytes).
- **Settings** are one JSON document decoded key by key (`AppSettings.init(from:)`): when adding a preference, add it to `CodingKeys` and the decoder with a default — never rely on synthesized `Codable`, or older saved settings reset. Restore/import go through `AppEnvironment.restoreBackup` / `importArchive`, which reload settings and reminders live.
- **Trash**: shown as a tab of the Backlog page (`BacklogTabs`, used by both `BacklogView` and `TrashView`); `Destination.trash` still exists for ⌘7 and routing, but the sidebar lists only Backlog and highlights it for `.trash`. Deleting a task sets `WorkTask.deletedAt` (schema v4) instead of removing the row. `TaskQuery.trash` defaults to `.excluded`, and session/event/note range reads skip trashed tasks (`TableMapping.liveTasksOnly`), so new queries must keep that filter. `TaskService.require` refuses changes to trashed tasks; `moveToTrash` / `restoreFromTrash` / `emptyTrash` / `purgeExpiredTrash` (30 days, `TrashPolicy`, run at launch) manage it, and `delete(_:)` is the permanent delete.
- **Calendar**: Upcoming is a month calendar. Events come from `CalendarEventSource` (`EventKitCalendarSource` in the app, `StaticCalendarSource` in tests/snapshots — pass it to `AppEnvironment.inMemory(calendarSource:)`), are read-only and never stored. `CalendarService.agendas(in:)` + `DayAgendaBuilder` produce each day's entries and conflicts; `TaskService.addCalendarEvent` creates a task linked by `calendarEventID`. The page is the month grid only: clicking a day opens `UpcomingSidePanel` on the right (`Router.isDayPanelOpen`), which shows `DayPanel` or, when a task is selected, its `TaskDetailView` with a back button — Upcoming uses this instead of `.taskDetailPanel()`. Its **+** calls `app.openQuickAdd(on:)` (`Router.quickAddDay`). Calendar access needs the `NSCalendarsFullAccessUsageDescription` key that `Scripts/package.sh` writes — unbundled `swift run` reports access as restricted. `KYNORA_SNAPSHOT_DIR` snapshots use demo events (`DemoData.calendarEvents`) and also capture `upcoming-day.png`.
- **Today**: `Destination.today` replaces the old Today Planning + Workload pages. `TodayView` shows a "Plan your day" prompt until `DailyPlan.isConfirmed`, then the workload: running task and *Watch out* on top, then the same two tabs as the sheet (`TodayPlanningSheet.DayTab`) — *Today's plan* (progress + task list) and *Today's Gantt*. Planning happens in `TodayPlanningSheet`, presented from `Router.planning` (`app.openPlanning(focusing:)`; `PlanningRequest.showsGantt` opens it on the Gantt tab) — its right side has two tabs, *Today's plan* and *Today's Gantt*; `AppModel.run(.plan(on: today))` opens it automatically on the moved task. Time suggestions come from `ScheduleGapFinder` over `DayAgenda.busyIntervals`. The Gantt is `GanttChartView` over `DayGanttBuilder` rows — one row per task/meeting, plan bar vs actual segments taken only from work sessions (no dragging), meetings via `DayAgenda.ganttEvents`. Each day can have its own hours: `WorkingHours` (start, end, overtime capped at 2h) stored on `DailyPlan` (schema v7, nil = settings), set via `PlanningService.setWorkingHours` / `WorkingHoursButton`, read in the UI with `app.workingHours(plan)`; capacity, `remainingCapacity(…, hours:)`, slot suggestions and the Gantt axis all use it. `GanttChartView(fillsHeight: true)` fills its container (Today's Gantt tab sets `PageScaffold(scrolls: false)`). Story points live on `WorkTask.points` (schema v6, edited through `TaskPatch.points`); `PlanningService.velocity(for:)` / `VelocityCalculator` give points per working day. Snapshots capture `today.png` and the sheet as `today-planning.png` / `today-planning-gantt.png`.
- **Backlog** (formerly Inbox): undated work. The status case is `TaskStatus.backlog` but its stored raw value stays `"inbox"` — never change it, the database and archives depend on it. Quick Add has an always-visible Date row (`QuickAddModel.plannedDayOverride`, double-optional so "Backlog" can override a date typed in the text) and *Add details* (priority, category, estimate, deadline, notes) open by default (`isAdvancedShown = true`).
- **Sample data** lives in a separate `example.sqlite` selected by `DatabaseMode` before any DB opens — never mixed into the user's `kynora.sqlite`.

## Tests

`DomainTests` (pure engines, fixed clock, DST-bearing `Europe/Berlin` calendar via `Fixture` in `Support.swift`), `PersistenceTests` (real SQLite, in-memory and on-disk), `ExportTests` (ZIP/XLSX bytes, determinism), `WorkflowTests` (end-to-end journeys over `AppEnvironment.inMemory()` with a hand-driven clock and the recording notification double). There is no UI test target; UI changes can only be checked by build, tests and `KYNORA_SNAPSHOT_DIR` snapshots.

## Docs

- `docs/ARCHITECTURE.md` — schema, integrity rules, decisions and trade-offs.
- `docs/TASKS.md` — backlog from the code review (Indonesian), worked one task at a time; keep its checkboxes up to date.
