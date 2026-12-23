import Foundation
import os
import Domain
import Persistence

/// Makes complete backups — on the user's schedule or on request — and
/// removes automatic ones that have outlived the user's limits.
public actor AutoBackupService {
    public enum Outcome: Sendable, Equatable {
        case notDue
        case succeeded
        /// `isFirst` is false while the same trouble keeps repeating.
        case failed(message: String, isFirst: Bool)
    }

    /// What Settings shows.
    public struct Status: Sendable, Equatable {
        public var lastBackupAt: Date?
        public var count = 0
        public var bytes = 0
        public var failure: String?
        public init() {}
    }

    private static let logger = Logger(subsystem: "com.kynora.app", category: "autobackup")
    /// After a failure, wait before trying the schedule again.
    private static let retryInterval: TimeInterval = 3600

    private let backup: BackupService
    private let attachmentsDirectory: URL
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding
    private let isAvailable: Bool

    private var isWorking = false
    private var failure: (message: String, at: Date, folder: URL)?

    init(
        backup: BackupService,
        attachmentsDirectory: URL,
        timeSource: any TimeSource,
        settings: any SettingsProviding,
        isAvailable: Bool
    ) {
        self.backup = backup
        self.attachmentsDirectory = attachmentsDirectory
        self.timeSource = timeSource
        self.settings = settings
        self.isAvailable = isAvailable
    }

    /// Kynora's own folder, used until the user picks another.
    public static var defaultFolder: URL {
        DatabaseStack.defaultURL().deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
    }

    nonisolated public var folder: URL {
        settings.current.backup.folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultFolder
    }

    public func status() -> Status {
        var status = Status()
        let found = packages()
        status.count = found.count
        status.bytes = found.reduce(0) { $0 + $1.copy.bytes }
        status.lastBackupAt = found.map(\.copy.createdAt).max()
        // A folder the user has since replaced no longer matters.
        status.failure = failure.flatMap { $0.folder == folder ? $0.message : nil }
        return status
    }

    public func runIfDue() async -> Outcome {
        guard isAvailable, !isWorking, settings.current.backup.isEnabled else { return .notDue }
        let now = timeSource.now
        if let failure, failure.folder == folder, now.timeIntervalSince(failure.at) < Self.retryInterval { return .notDue }
        let schedule = BackupSchedule(settings: settings.current, calendar: timeSource.calendar)
        guard schedule.isDue(now: now, lastBackup: lastBackupAt()) else { return .notDue }

        let wasFailing = failure != nil
        do {
            try await write(origin: .automatic)
            return .succeeded
        } catch {
            return .failed(message: Self.message(for: error), isFirst: !wasFailing)
        }
    }

    /// "Back up now". Kept until the user removes it.
    public func backUpNow() async throws {
        guard !isWorking else { throw DomainError.conflict("A backup is already running.") }
        try await write(origin: .manual)
    }

    /// A backup made right before data is erased: always with attachments,
    /// whatever the settings say, and never removed automatically.
    func backUpBeforeErasing() async throws -> URL {
        guard !isWorking else { throw DomainError.conflict("A backup is already running.") }
        return try await write(origin: .manual, includesAttachments: true)
    }

    /// A complete backup at a place the user chose.
    public func export(to destination: URL) async throws {
        try await build(at: destination, origin: .manual)
    }

    // MARK: - Writing

    @discardableResult
    private func write(origin: BackupPackage.Manifest.Origin, includesAttachments: Bool? = nil) async throws -> URL {
        isWorking = true
        defer { isWorking = false }
        let target = folder
        let destination = freeName(in: target)
        do {
            if settings.current.backup.folderPath == nil {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else if !BackupPackage.isDirectory(target) {
                // Never recreate it: an unplugged disk would otherwise get a
                // look-alike folder on this Mac.
                throw DomainError.persistence("The backup folder “\(target.lastPathComponent)” is not available.")
            }
            try await build(at: destination, origin: origin, includesAttachments: includesAttachments)
            failure = nil
        } catch {
            Self.logger.error("Backup failed: \(error.localizedDescription, privacy: .public)")
            failure = (Self.message(for: error), timeSource.now, target)
            throw error
        }
        // Only reached once the new backup is complete.
        if origin == .automatic { removeExpired() }
        return destination
    }

    nonisolated func freeName(in folder: URL, fileExtension: String = BackupPackage.fileExtension) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeSource.calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "Kynora \(formatter.string(from: timeSource.now))"
        var candidate = folder.appendingPathComponent("\(base).\(fileExtension)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(suffix).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }

    /// Builds the backup beside its destination and moves it into place when
    /// complete, so a half-written one never looks like a backup.
    @discardableResult
    func build(
        at destination: URL,
        origin: BackupPackage.Manifest.Origin,
        includesAttachments: Bool? = nil
    ) async throws -> BackupPackage.Manifest {
        let fileManager = FileManager.default
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".kynora-\(UUID().uuidString).partial", isDirectory: true)
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: partial) }

        // Checks the snapshot's integrity before returning.
        try await backup.backup(to: partial.appendingPathComponent(BackupPackage.databaseName))

        let includesAttachments = includesAttachments ?? settings.current.backup.includesAttachments
        if includesAttachments, BackupPackage.isDirectory(attachmentsDirectory) {
            try fileManager.copyItem(
                at: attachmentsDirectory,
                to: partial.appendingPathComponent(BackupPackage.attachmentsName)
            )
        }
        let manifest = BackupPackage.Manifest(
            origin: origin, createdAt: timeSource.now, includesAttachments: includesAttachments
        )
        try JSONEncoder().encode(manifest).write(to: partial.appendingPathComponent(BackupPackage.manifestName))

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: partial)
        } else {
            try fileManager.moveItem(at: partial, to: destination)
        }
        Self.logger.info("Backup written (\(origin.rawValue, privacy: .public))")
        return manifest
    }

    // MARK: - Existing backups

    /// Reads the manifests only; checked every minute.
    private func lastBackupAt() -> Date? {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return found.compactMap { BackupPackage.manifest(at: $0)?.createdAt }.max()
    }

    private func packages() -> [(url: URL, origin: BackupPackage.Manifest.Origin, copy: BackupSchedule.Copy)] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return found.compactMap { url in
            guard let manifest = BackupPackage.manifest(at: url) else { return nil }
            return (url, manifest.origin, BackupSchedule.Copy(
                id: url.path, createdAt: manifest.createdAt, bytes: BackupPackage.byteCount(of: url)
            ))
        }
    }

    private func removeExpired() {
        let schedule = BackupSchedule(settings: settings.current, calendar: timeSource.calendar)
        let automatic = packages().filter { $0.origin == .automatic }.map(\.copy)
        for copy in schedule.expired(automatic, now: timeSource.now) {
            do {
                try FileManager.default.removeItem(at: URL(fileURLWithPath: copy.id))
            } catch {
                Self.logger.error("Could not remove an old backup: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
