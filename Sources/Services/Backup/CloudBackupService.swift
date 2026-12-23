import Foundation
import os
import Domain
import Persistence

/// Puts finished backups in a folder that a cloud app uploads. Only ever an
/// extra copy: when it fails, the local backup is not affected.
public actor CloudBackupService {
    public struct Place: Hashable, Sendable, Identifiable {
        public var id: String { url.path }
        public var name: String
        public var url: URL
    }

    private static let logger = Logger(subsystem: "com.kynora.app", category: "cloudbackup")
    private static let retryInterval: TimeInterval = 3600
    static let folderName = "Kynora Backups"

    private let backup: BackupService
    private let builder: AutoBackupService
    private let attachmentsDirectory: URL
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding
    private let passwords: any PasswordStoring
    private let isAvailable: Bool
    /// Where to look for cloud apps; `nil` = nowhere (tests, snapshots).
    private let home: URL?

    private var isWorking = false
    private var failure: (message: String, at: Date, folder: URL)?
    /// The newest copy, so a cloud folder is not read every half minute.
    private var newest: (folder: URL, at: Date?)?

    init(
        backup: BackupService, builder: AutoBackupService, attachmentsDirectory: URL, timeSource: any TimeSource,
        settings: any SettingsProviding, passwords: any PasswordStoring, isAvailable: Bool, home: URL?
    ) {
        self.backup = backup
        self.builder = builder
        self.attachmentsDirectory = attachmentsDirectory
        self.timeSource = timeSource
        self.settings = settings
        self.passwords = passwords
        self.isAvailable = isAvailable
        self.home = home
    }

    private var preferences: CloudBackupPreferences { settings.current.cloudBackup }

    /// Kynora's own folder inside the one the user chose.
    nonisolated public var folder: URL? {
        settings.current.cloudBackup.folderPath.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(Self.folderName, isDirectory: true)
        }
    }

    /// Off the main thread: macOS may hold the read while it asks the user.
    public func availablePlaces() -> [Place] { home.map(Self.places) ?? [] }

    /// The folders of cloud apps found on this Mac.
    nonisolated static func places(home: URL) -> [Place] {
        var places: [Place] = []
        let iCloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if BackupPackage.isDirectory(iCloud) { places.append(Place(name: "iCloud Drive", url: iCloud)) }
        let storage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let found = (try? FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for url in found.sorted(by: { $0.path < $1.path }) {
            let name = url.lastPathComponent
            if name.hasPrefix("GoogleDrive") {
                // Its top level only holds other folders; files go in "My Drive".
                let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                let own = url.appendingPathComponent("My Drive", isDirectory: true)
                if let drive = BackupPackage.isDirectory(own) ? own : inside.first(where: BackupPackage.isDirectory) {
                    places.append(Place(name: name.replacingOccurrences(of: "GoogleDrive-", with: "Google Drive · "), url: drive))
                }
            } else if name.hasPrefix("OneDrive") {
                places.append(Place(name: name.replacingOccurrences(of: "OneDrive-", with: "OneDrive · "), url: url))
            }
        }
        return places
    }

    // MARK: - Password

    nonisolated public func setPassword(_ password: String?) throws { try passwords.save(password) }

    nonisolated public func hasPassword() -> Bool { ((try? passwords.password()) ?? nil)?.isEmpty == false }

    // MARK: - Copying

    /// `afterLocalBackup` when a local backup has just been made.
    func runIfDue(afterLocalBackup: Bool) async -> AutoBackupService.Outcome {
        let preferences = preferences
        guard isAvailable, !isWorking, preferences.isEnabled, let folder else { return .notDue }
        let now = timeSource.now
        switch preferences.schedule {
        case .manual: return .notDue
        case .withLocal: guard afterLocalBackup else { return .notDue }
        case .weekly:
            if let failure, failure.folder == folder, now.timeIntervalSince(failure.at) < Self.retryInterval { return .notDue }
            if newest?.folder != folder { newest = (folder, copies(in: folder).map(\.copy.createdAt).max()) }
            var rules = settings.current
            rules.backup.isEnabled = true
            rules.backup.frequency = .weekly
            guard BackupSchedule(settings: rules, calendar: timeSource.calendar).isDue(now: now, lastBackup: newest?.at) else { return .notDue }
        }
        let wasFailing = failure != nil
        do {
            try await write(origin: .automatic)
            return .succeeded
        } catch {
            return .failed(message: error.localizedDescription, isFirst: !wasFailing)
        }
    }

    public func copyNow() async throws {
        guard !isWorking else { throw DomainError.conflict("A backup is already running.") }
        try await write(origin: .manual)
    }

    /// Writes and removes a small file, to prove the folder can be used.
    public func testDestination() throws {
        let folder = try readyFolder()
        let probe = folder.appendingPathComponent(".kynora-test-\(UUID().uuidString)")
        do {
            try Data("Kynora".utf8).write(to: probe)
            try FileManager.default.removeItem(at: probe)
        } catch {
            throw DomainError.persistence("Kynora cannot write to that folder: \(error.localizedDescription)")
        }
    }

    public func status() -> AutoBackupService.Status {
        var status = AutoBackupService.Status()
        guard let folder else { return status }
        let found = copies(in: folder)
        status.count = found.count
        status.bytes = found.reduce(0) { $0 + $1.copy.bytes }
        status.lastBackupAt = found.map(\.copy.createdAt).max()
        status.failure = failure.flatMap { $0.folder == folder ? $0.message : nil }
        return status
    }

    private func readyFolder() throws -> URL {
        guard let folder else { throw DomainError.invalidInput("Choose a folder for the cloud copy first.") }
        let parent = folder.deletingLastPathComponent()
        // The cloud app is gone or signed out: a folder made here would only
        // look like a cloud folder.
        guard BackupPackage.isDirectory(parent) else {
            throw DomainError.persistence("The cloud folder “\(parent.lastPathComponent)” is not available.")
        }
        guard folder.standardizedFileURL != builder.folder.standardizedFileURL else {
            throw DomainError.invalidInput("The cloud copy needs a different folder than the local backup.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(origin: BackupPackage.Manifest.Origin) async throws {
        isWorking = true
        defer { isWorking = false }
        let preferences = preferences
        do {
            let folder = try readyFolder()
            let fileManager = FileManager.default
            // Built completely on this Mac first; the cloud folder only ever
            // receives a finished copy.
            let scratch = fileManager.temporaryDirectory.appendingPathComponent("kynora-cloud-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fileManager.removeItem(at: scratch) }

            let package = scratch.appendingPathComponent("backup.\(BackupPackage.fileExtension)", isDirectory: true)
            let manifest: BackupPackage.Manifest
            if preferences.isPartial {
                manifest = try await writePartial(preferences, origin: origin, to: package)
            } else {
                manifest = try await builder.build(at: package, origin: origin, includesAttachments: true)
            }

            var finished = package
            if preferences.isEncrypted {
                guard let password = try passwords.password(), !password.isEmpty else {
                    throw DomainError.invalidInput("Set a password for the cloud copy first.")
                }
                let zip = scratch.appendingPathComponent("backup.zip")
                try await BackupPackage.runDitto(["-c", "-k", package.path, zip.path])
                finished = scratch.appendingPathComponent("backup.\(BackupCipher.fileExtension)")
                try BackupCipher.encrypt(zip, to: finished, password: password, manifest: manifest)
            }

            let destination = builder.freeName(in: folder, fileExtension: finished.pathExtension)
            let partial = folder.appendingPathComponent(".kynora-\(UUID().uuidString).partial")
            defer { try? fileManager.removeItem(at: partial) }
            try fileManager.copyItem(at: finished, to: partial)
            try fileManager.moveItem(at: partial, to: destination)
            failure = nil
            newest = (folder, manifest.createdAt)
            Self.logger.info("Cloud copy written")
            if origin == .automatic { removeExpired(in: folder) }
        } catch {
            Self.logger.error("Cloud copy failed: \(error.localizedDescription, privacy: .public)")
            if let folder { failure = (error.localizedDescription, timeSource.now, folder) }
            throw error
        }
    }

    private func writePartial(
        _ preferences: CloudBackupPreferences, origin: BackupPackage.Manifest.Origin, to package: URL
    ) async throws -> BackupPackage.Manifest {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: package, withIntermediateDirectories: true)
        let archive = try BackupService.decodeArchive(try await backup.exportArchive())
            .limited(to: preferences, today: timeSource.today, calendar: timeSource.calendar)
        try BackupService.encodeArchive(archive).write(to: package.appendingPathComponent(BackupPackage.archiveName))
        let files = package.appendingPathComponent(BackupPackage.attachmentsName, isDirectory: true)
        for taskID in Set(archive.attachments.map(\.taskID)) {
            let source = attachmentsDirectory.appendingPathComponent(taskID.rawValue)
            guard BackupPackage.isDirectory(source) else { continue }
            try fileManager.createDirectory(at: files, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: files.appendingPathComponent(taskID.rawValue))
        }
        let manifest = BackupPackage.Manifest(
            origin: origin, createdAt: timeSource.now, includesAttachments: preferences.includes(.attachments), isPartial: true
        )
        try JSONEncoder().encode(manifest).write(to: package.appendingPathComponent(BackupPackage.manifestName))
        return manifest
    }

    // MARK: - Existing copies

    private func copies(in folder: URL) -> [(origin: BackupPackage.Manifest.Origin, copy: BackupSchedule.Copy)] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return found.compactMap { url in
            guard let manifest = BackupPackage.manifest(at: url) ?? BackupCipher.manifest(of: url), manifest.app == "com.kynora.app" else { return nil }
            let bytes = BackupPackage.isDirectory(url)
                ? BackupPackage.byteCount(of: url) : (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return (manifest.origin, BackupSchedule.Copy(id: url.path, createdAt: manifest.createdAt, bytes: bytes))
        }
    }

    private func removeExpired(in folder: URL) {
        var rules = settings.current
        rules.backup.retentionDays = preferences.retentionDays
        rules.backup.maxMegabytes = preferences.maxMegabytes
        let automatic = copies(in: folder).filter { $0.origin == .automatic }.map(\.copy)
        for copy in BackupSchedule(settings: rules, calendar: timeSource.calendar).expired(automatic, now: timeSource.now) {
            do {
                try FileManager.default.removeItem(at: URL(fileURLWithPath: copy.id))
            } catch {
                Self.logger.error("Could not remove an old cloud copy: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
