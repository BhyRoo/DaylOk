import Foundation
import os
import Domain

/// Forward-only, versioned schema migrations.
///
/// Each migration is applied exactly once, inside its own transaction, and the
/// schema version is bumped with it. Adding a migration is the *only* way the
/// schema changes — there is no "create if not exists" drift.
public struct Migration: Sendable {
    public let version: Int
    public let name: String
    public let sql: String

    public init(version: Int, name: String, sql: String) {
        self.version = version
        self.name = name
        self.sql = sql
    }
}

public struct Migrator: Sendable {
    private let logger = Logger(subsystem: "com.kynora.app", category: "migrator")
    private let migrations: [Migration]

    public init(migrations: [Migration] = Migrator.all) {
        self.migrations = migrations.sorted { $0.version < $1.version }
    }

    public var latestVersion: Int { migrations.last?.version ?? 0 }

    /// Brings `database` to `latestVersion`. Each migration and its version
    /// bump commit together; a failing migration is rolled back, leaving the
    /// database at the last fully-applied version and the connection usable.
    @discardableResult
    public func migrate(_ database: SQLiteDatabase) async throws -> Int {
        let current = try await database.userVersion()
        guard current <= latestVersion else {
            throw DomainError.persistence(
                "Database schema version \(current) is newer than this app supports (\(latestVersion))."
            )
        }
        let pending = migrations.filter { $0.version > current }
        guard !pending.isEmpty else { return current }

        for migration in pending {
            logger.info("Applying migration \(migration.version) \(migration.name, privacy: .public)")
            try await database.applyMigration(version: migration.version, script: migration.sql)
        }
        return latestVersion
    }

    public static let all: [Migration] = [v1, v2, v3, v4, v5, v6, v7, v8, v9, v10, v11, v12]

    static let v1 = Migration(version: 1, name: "initial-schema", sql: """
    CREATE TABLE categories (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        color_hex TEXT NOT NULL DEFAULT '#8E8E93',
        symbol TEXT NOT NULL DEFAULT 'folder',
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_archived INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL
    );
    CREATE UNIQUE INDEX idx_categories_name ON categories(name COLLATE NOCASE);

    CREATE TABLE recurrence_templates (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        details TEXT NOT NULL DEFAULT '',
        category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
        priority INTEGER NOT NULL DEFAULT 1,
        estimated_minutes INTEGER,
        rule TEXT NOT NULL,
        scheduled_start_minutes INTEGER,
        is_active INTEGER NOT NULL DEFAULT 1,
        source TEXT NOT NULL DEFAULT 'manual',
        last_generated_day INTEGER,
        created_at REAL NOT NULL
    );

    CREATE TABLE tasks (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        details TEXT NOT NULL DEFAULT '',
        category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
        category_name_snapshot TEXT,
        priority INTEGER NOT NULL DEFAULT 1,
        status TEXT NOT NULL DEFAULT 'inbox',
        planned_day INTEGER,
        scheduled_start_minutes INTEGER,
        due_at REAL,
        estimated_minutes INTEGER,
        completion_percent INTEGER NOT NULL DEFAULT 0,
        recurrence_rule TEXT,
        template_id TEXT REFERENCES recurrence_templates(id) ON DELETE SET NULL,
        occurrence_key TEXT,
        plan_order INTEGER NOT NULL DEFAULT 0,
        carried_over_count INTEGER NOT NULL DEFAULT 0,
        delay_reason TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        completed_at REAL,
        cancelled_at REAL
    );
    CREATE INDEX idx_tasks_planned_day ON tasks(planned_day);
    CREATE INDEX idx_tasks_status ON tasks(status);
    CREATE INDEX idx_tasks_due_at ON tasks(due_at);
    CREATE INDEX idx_tasks_category ON tasks(category_id);
    CREATE INDEX idx_tasks_updated ON tasks(updated_at);
    -- Makes recurring generation idempotent: one task per template occurrence.
    CREATE UNIQUE INDEX idx_tasks_occurrence ON tasks(template_id, occurrence_key)
        WHERE template_id IS NOT NULL AND occurrence_key IS NOT NULL;

    CREATE TABLE work_sessions (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        started_at REAL NOT NULL,
        ended_at REAL,
        note TEXT
    );
    CREATE INDEX idx_sessions_task ON work_sessions(task_id);
    CREATE INDEX idx_sessions_started ON work_sessions(started_at);

    CREATE TABLE task_events (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        at REAL NOT NULL,
        from_status TEXT,
        to_status TEXT,
        detail TEXT
    );
    CREATE INDEX idx_events_task_at ON task_events(task_id, at);
    CREATE INDEX idx_events_at ON task_events(at);

    CREATE TABLE notes (
        id TEXT PRIMARY KEY,
        task_id TEXT,
        day INTEGER NOT NULL,
        kind TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_notes_task ON notes(task_id);
    CREATE INDEX idx_notes_day ON notes(day);

    CREATE TABLE daily_plans (
        day INTEGER PRIMARY KEY,
        capacity_minutes INTEGER NOT NULL,
        confirmed_at REAL,
        reviewed_at REAL,
        summary TEXT NOT NULL DEFAULT '',
        blockers TEXT NOT NULL DEFAULT ''
    );

    CREATE TABLE daily_plan_items (
        day INTEGER NOT NULL,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        order_index INTEGER NOT NULL DEFAULT 0,
        planned_minutes INTEGER,
        PRIMARY KEY (day, task_id)
    );

    CREATE TABLE recommendation_decisions (
        signature TEXT PRIMARY KEY,
        decision TEXT NOT NULL,
        decided_at REAL NOT NULL
    );

    CREATE TABLE reminders (
        id TEXT PRIMARY KEY,
        task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
        fire_at REAL NOT NULL,
        kind TEXT NOT NULL,
        delivered_at REAL
    );
    CREATE INDEX idx_reminders_fire_at ON reminders(fire_at);
    CREATE INDEX idx_reminders_task ON reminders(task_id);

    CREATE TABLE settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    """)

    static let v2 = Migration(version: 2, name: "task-attachments", sql: """
    CREATE TABLE attachments (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        display_name TEXT NOT NULL,
        stored_name TEXT NOT NULL,
        byte_size INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_attachments_task ON attachments(task_id);
    """)
}

extension Migrator {
    /// Finding the running session(s) is on every hot path (menu bar, timers,
    /// start/pause); a partial index keeps it from scanning every session ever.
    static let v3 = Migration(version: 3, name: "running-sessions-index", sql: """
    CREATE INDEX idx_sessions_running ON work_sessions(started_at) WHERE ended_at IS NULL;
    """)
}

extension Migrator {
    /// The Trash: a deleted task keeps its row (and its history) with
    /// `deleted_at` set until it is restored, deleted permanently, or expires.
    static let v4 = Migration(version: 4, name: "task-trash", sql: """
    ALTER TABLE tasks ADD COLUMN deleted_at REAL;
    CREATE INDEX idx_tasks_deleted ON tasks(deleted_at) WHERE deleted_at IS NOT NULL;
    """)
}

extension Migrator {
    /// Tasks created from a calendar event remember which occurrence, so the
    /// calendar can show the meeting as already added.
    static let v5 = Migration(version: 5, name: "task-calendar-link", sql: """
    ALTER TABLE tasks ADD COLUMN calendar_event_id TEXT;
    CREATE INDEX idx_tasks_calendar_event ON tasks(calendar_event_id) WHERE calendar_event_id IS NOT NULL;
    """)
}

extension Migrator {
    /// Story points per task, for velocity.
    static let v6 = Migration(version: 6, name: "task-points", sql: """
    ALTER TABLE tasks ADD COLUMN points INTEGER;
    """)
}

extension Migrator {
    /// Per-day working hours and allowed overtime on a plan.
    static let v7 = Migration(version: 7, name: "plan-working-hours", sql: """
    ALTER TABLE daily_plans ADD COLUMN workday_start INTEGER;
    ALTER TABLE daily_plans ADD COLUMN workday_end INTEGER;
    ALTER TABLE daily_plans ADD COLUMN overtime_minutes INTEGER;
    """)
}

extension Migrator {
    /// What was in the calendars at the last look, to notice what is new. Only
    /// ids, times and state: titles stay in the calendar.
    static let v8 = Migration(version: 8, name: "calendar-inbox", sql: """
    CREATE TABLE calendar_events_seen (
        id TEXT PRIMARY KEY,
        series_id TEXT NOT NULL,
        calendar_id TEXT NOT NULL,
        start_at REAL NOT NULL,
        end_at REAL NOT NULL,
        change TEXT,
        previous_start_at REAL,
        changed_at REAL
    );
    CREATE TABLE calendars_known (
        id TEXT PRIMARY KEY,
        added_at REAL
    );
    """)
}

extension Migrator {
    static let v9 = Migration(version: 9, name: "checklists", sql: """
    CREATE TABLE checklist_items (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        done_at REAL
    );
    CREATE INDEX idx_checklist_task ON checklist_items(task_id);
    """)

    static let v10 = Migration(version: 10, name: "habits", sql: """
    CREATE TABLE habits (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        symbol TEXT NOT NULL,
        color_hex TEXT NOT NULL,
        schedule TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        start_day INTEGER NOT NULL,
        archived_at REAL
    );
    CREATE TABLE habit_checks (
        habit_id TEXT NOT NULL REFERENCES habits(id) ON DELETE CASCADE,
        day INTEGER NOT NULL,
        PRIMARY KEY (habit_id, day)
    );
    """)

    static let v11 = Migration(version: 11, name: "projects", sql: """
    CREATE TABLE projects (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        details TEXT NOT NULL DEFAULT '',
        color_hex TEXT NOT NULL,
        target_day INTEGER,
        created_at REAL NOT NULL,
        archived_at REAL
    );
    ALTER TABLE tasks ADD COLUMN project_id TEXT REFERENCES projects(id) ON DELETE SET NULL;
    CREATE INDEX idx_tasks_project ON tasks(project_id) WHERE project_id IS NOT NULL;
    """)

    /// Records of periodic screenshots; the images are files of their own.
    static let v12 = Migration(version: 12, name: "screen-captures", sql: """
    CREATE TABLE screen_captures (
        id TEXT PRIMARY KEY,
        taken_at REAL NOT NULL,
        day INTEGER NOT NULL,
        task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
        file_name TEXT,
        byte_size INTEGER NOT NULL DEFAULT 0,
        is_unchanged INTEGER NOT NULL DEFAULT 0,
        deleted_at REAL,
        sent_at REAL
    );
    CREATE INDEX idx_captures_day ON screen_captures(day);
    CREATE INDEX idx_captures_task ON screen_captures(task_id) WHERE task_id IS NOT NULL;
    """)
}
