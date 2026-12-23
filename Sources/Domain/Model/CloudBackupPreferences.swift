import Foundation

/// The extra copy in a folder that a cloud app (iCloud Drive, Google Drive,
/// OneDrive…) uploads. Separate from the local backup; off until turned on.
public struct CloudBackupPreferences: Hashable, Codable, Sendable {
    public enum Schedule: String, Codable, CaseIterable, Sendable {
        /// Right after each local backup.
        case withLocal
        case weekly
        case manual
    }

    /// Tasks, with their categories, projects, steps, sessions and history,
    /// always go along: everything else depends on them.
    public enum Part: String, Codable, CaseIterable, Sendable {
        case plans, notes, recurring, reminders, habits, settings, attachments
    }

    public var isEnabled = false
    public var folderPath: String?
    public var schedule = Schedule.withLocal
    /// `nil` = everything, a complete backup.
    public var parts: Set<Part>?
    /// Only the last months; `nil` = all. Open tasks always go along.
    public var months: Int?
    public var retentionDays: Int? = 30
    public var maxMegabytes: Int?
    /// The password itself is in the Keychain.
    public var isEncrypted = false

    public init() {}

    /// A partial copy is merged on restore instead of replacing everything.
    public var isPartial: Bool { parts != nil || months != nil }

    public func includes(_ part: Part) -> Bool { parts?.contains(part) ?? true }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, folderPath, schedule, parts, months, retentionDays, maxMegabytes, isEncrypted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? isEnabled
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        schedule = (try? container.decodeIfPresent(Schedule.self, forKey: .schedule)) ?? schedule
        parts = try container.decodeIfPresent([String].self, forKey: .parts).map { Set($0.compactMap(Part.init)) }
        months = try container.decodeIfPresent(Int.self, forKey: .months)
        if container.contains(.retentionDays) { retentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays) }
        maxMegabytes = try container.decodeIfPresent(Int.self, forKey: .maxMegabytes)
        isEncrypted = try container.decodeIfPresent(Bool.self, forKey: .isEncrypted) ?? isEncrypted
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(folderPath, forKey: .folderPath)
        try container.encode(schedule, forKey: .schedule)
        try container.encodeIfPresent(parts?.map(\.rawValue).sorted(), forKey: .parts)
        try container.encodeIfPresent(months, forKey: .months)
        // `null` = forever; a missing key is the default.
        try container.encode(retentionDays, forKey: .retentionDays)
        try container.encodeIfPresent(maxMegabytes, forKey: .maxMegabytes)
        try container.encode(isEncrypted, forKey: .isEncrypted)
    }
}
