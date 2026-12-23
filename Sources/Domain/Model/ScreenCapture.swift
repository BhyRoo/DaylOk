import Foundation

public typealias ScreenCaptureID = Identifier<ScreenCapture>

/// One periodic screenshot. The image is a file; this is its record, which
/// stays when the image is deleted, so a report shows that one was removed.
public struct ScreenCapture: Identifiable, Hashable, Sendable {
    public var id: ScreenCaptureID
    public var takenAt: Date
    public var day: EpochDay
    /// The task running at that moment.
    public var taskID: TaskID?
    /// `nil` when the screen had not changed, or the image is gone.
    public var fileName: String?
    public var byteSize: Int
    /// The screen looked the same as in the capture before.
    public var isUnchanged: Bool
    /// The user deleted the image by hand.
    public var deletedAt: Date?
    public var sentAt: Date?

    public init(
        id: ScreenCaptureID = ScreenCaptureID(), takenAt: Date, day: EpochDay, taskID: TaskID? = nil,
        fileName: String? = nil, byteSize: Int = 0, isUnchanged: Bool = false, deletedAt: Date? = nil, sentAt: Date? = nil
    ) {
        self.id = id
        self.takenAt = takenAt
        self.day = day
        self.taskID = taskID
        self.fileName = fileName
        self.byteSize = byteSize
        self.isUnchanged = isUnchanged
        self.deletedAt = deletedAt
        self.sentAt = sentAt
    }
}
