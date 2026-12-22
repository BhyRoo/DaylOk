import Foundation

public typealias AttachmentID = Identifier<TaskAttachment>

/// A file, image or screenshot attached to a task.
///
/// The row only ever carries *metadata* — `storedName` points at the actual
/// bytes on disk (see `AttachmentService`), so the database stays small and a
/// 50 MB PDF doesn't inflate every SQLite backup.
public struct TaskAttachment: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case file
        case image
        case screenshot

        public var symbolName: String {
            switch self {
            case .file: "doc"
            case .image: "photo"
            case .screenshot: "camera.viewfinder"
            }
        }
    }

    public var id: AttachmentID
    public var taskID: TaskID
    public var kind: Kind
    /// The name the user knows it by (the original filename for an imported
    /// file; a generated, readable name for a screenshot).
    public var displayName: String
    /// The name it is actually stored under on disk — a stable identifier
    /// (the attachment id plus extension), immune to renames or filename
    /// collisions between attachments.
    public var storedName: String
    public var byteSize: Int
    public var createdAt: Date

    public init(
        id: AttachmentID = AttachmentID(),
        taskID: TaskID,
        kind: Kind,
        displayName: String,
        storedName: String,
        byteSize: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.taskID = taskID
        self.kind = kind
        self.displayName = displayName
        self.storedName = storedName
        self.byteSize = byteSize
        self.createdAt = createdAt
    }

    /// Whether this attachment can be shown as an inline thumbnail rather
    /// than just a filename and an icon.
    public var isPreviewable: Bool {
        kind == .image || kind == .screenshot
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }
}
