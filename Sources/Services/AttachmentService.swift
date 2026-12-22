import Foundation
import os
import Domain

/// The attachment operations services depend on. `AttachmentService` is the
/// file-system implementation; tests and previews can substitute their own.
public protocol AttachmentStoring: Sendable {
    func attachments(taskID: TaskID) async throws -> [TaskAttachment]
    @discardableResult
    func addFile(taskID: TaskID, from sourceURL: URL, kind: TaskAttachment.Kind?) async throws -> TaskAttachment
    @discardableResult
    func addData(taskID: TaskID, data: Data, displayName: String, kind: TaskAttachment.Kind) async throws -> TaskAttachment
    func url(for attachment: TaskAttachment) -> URL
    func delete(_ attachment: TaskAttachment) async throws
    /// Removes every attachment (rows and files) belonging to a task.
    func deleteAll(for taskID: TaskID) async throws
}

/// Owns the files behind `TaskAttachment` rows: where they live on disk, how
/// they get there, and how they're cleaned up.
///
/// The database only ever stores metadata (see `TaskAttachment`); this is
/// where the actual bytes are copied in, resolved back to a `URL`, and
/// removed — kept separate from `AttachmentStore` so the DB layer never has
/// to know what a file system is.
public struct AttachmentService: AttachmentStoring {
    private static let logger = Logger(subsystem: "com.daylok.app", category: "attachments")

    private let store: any AttachmentRepository
    public let rootDirectory: URL

    /// `rootDirectory` is the folder attachments are stored under, one
    /// sub-folder per task (so deleting a task's folder is one operation).
    public init(store: any AttachmentRepository, rootDirectory: URL) {
        self.store = store
        self.rootDirectory = rootDirectory
    }

    public static func defaultRootDirectory() -> URL {
        defaultRootDirectory(for: .real)
    }

    /// A separate folder per database mode, so an example database's
    /// attachments can never mingle with — or get deleted alongside — the
    /// real ones, and vice versa.
    public static func defaultRootDirectory(for mode: DatabaseMode) -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory())
        let folderName = mode == .example ? "ExampleAttachments" : "Attachments"
        return base.appendingPathComponent("DaylOk/\(folderName)")
    }

    public func attachments(taskID: TaskID) async throws -> [TaskAttachment] {
        try await store.attachments(taskID: taskID)
    }

    /// Copies an existing file (e.g. one the user picked in an `NSOpenPanel`)
    /// into attachment storage.
    @discardableResult
    public func addFile(
        taskID: TaskID,
        from sourceURL: URL,
        kind: TaskAttachment.Kind? = nil
    ) async throws -> TaskAttachment {
        let data = try Data(contentsOf: sourceURL)
        let originalName = sourceURL.lastPathComponent
        let resolvedKind = kind ?? (Self.isImageExtension(sourceURL.pathExtension) ? .image : .file)
        return try await addData(taskID: taskID, data: data, displayName: originalName, kind: resolvedKind)
    }

    /// Stores raw bytes directly — the path a captured screenshot or a
    /// pasteboard image takes, with no source file on disk to copy from.
    @discardableResult
    public func addData(
        taskID: TaskID,
        data: Data,
        displayName: String,
        kind: TaskAttachment.Kind
    ) async throws -> TaskAttachment {
        let attachmentID = AttachmentID()
        let ext = (displayName as NSString).pathExtension
        let storedName = ext.isEmpty ? attachmentID.rawValue : "\(attachmentID.rawValue).\(ext)"

        let folder = taskFolder(taskID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(storedName)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw DomainError.persistence("Could not save the attachment file: \(error.localizedDescription)")
        }

        let attachment = TaskAttachment(
            id: attachmentID,
            taskID: taskID,
            kind: kind,
            displayName: displayName,
            storedName: storedName,
            byteSize: data.count
        )
        do {
            try await store.save(attachment)
        } catch {
            // Don't leave an orphaned file behind if the DB row never lands.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        Self.logger.info("Stored attachment \(storedName, privacy: .public) (\(data.count) bytes)")
        return attachment
    }

    public func url(for attachment: TaskAttachment) -> URL {
        taskFolder(attachment.taskID).appendingPathComponent(attachment.storedName)
    }

    public func delete(_ attachment: TaskAttachment) async throws {
        try await store.delete(id: attachment.id)
        try? FileManager.default.removeItem(at: url(for: attachment))
    }

    /// Removes every attachment (rows and files) for a task. Called when the
    /// task itself is deleted — the database cascades the rows on its own,
    /// but nothing deletes the files unless this does.
    public func deleteAll(for taskID: TaskID) async throws {
        let existing = try await store.attachments(taskID: taskID)
        for attachment in existing {
            try? await store.delete(id: attachment.id)
        }
        try? FileManager.default.removeItem(at: taskFolder(taskID))
    }

    private func taskFolder(_ taskID: TaskID) -> URL {
        rootDirectory.appendingPathComponent(taskID.rawValue)
    }

    private static func isImageExtension(_ ext: String) -> Bool {
        ["png", "jpg", "jpeg", "heic", "gif", "tiff", "bmp", "webp"].contains(ext.lowercased())
    }
}
