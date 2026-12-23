import Foundation

/// What the user decided about automatic local backups. Off until they turn
/// it on.
public struct BackupPreferences: Hashable, Codable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Sendable {
        case daily
        case weekly
        /// Only when the user presses "Back up now".
        case manual
    }

    public var isEnabled: Bool
    public var frequency: Frequency
    /// Time of day, in minutes from midnight; `nil` = the end of the workday.
    public var timeMinutes: Int?
    /// The folder backups go to; `nil` = Kynora's own folder.
    public var folderPath: String?
    public var includesAttachments: Bool
    /// Days an automatic backup is kept; `nil` = forever.
    public var retentionDays: Int?
    /// Space automatic backups may use together; `nil` = no limit.
    public var maxMegabytes: Int?

    public init(
        isEnabled: Bool = false,
        frequency: Frequency = .daily,
        timeMinutes: Int? = nil,
        folderPath: String? = nil,
        includesAttachments: Bool = true,
        retentionDays: Int? = 30,
        maxMegabytes: Int? = nil
    ) {
        self.isEnabled = isEnabled
        self.frequency = frequency
        self.timeMinutes = timeMinutes
        self.folderPath = folderPath
        self.includesAttachments = includesAttachments
        self.retentionDays = retentionDays
        self.maxMegabytes = maxMegabytes
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, frequency, timeMinutes, folderPath, includesAttachments, retentionDays, maxMegabytes
    }

    /// Key by key, like `AppSettings`. For the optional limits a *missing* key
    /// means "never chosen" (default) and `null` means "no limit".
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? isEnabled
        frequency = (try? container.decodeIfPresent(Frequency.self, forKey: .frequency)) ?? frequency
        timeMinutes = try container.decodeIfPresent(Int.self, forKey: .timeMinutes)
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        includesAttachments = try container.decodeIfPresent(Bool.self, forKey: .includesAttachments) ?? includesAttachments
        if container.contains(.retentionDays) {
            retentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays)
        }
        maxMegabytes = try container.decodeIfPresent(Int.self, forKey: .maxMegabytes)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(frequency, forKey: .frequency)
        try container.encodeIfPresent(timeMinutes, forKey: .timeMinutes)
        try container.encodeIfPresent(folderPath, forKey: .folderPath)
        try container.encode(includesAttachments, forKey: .includesAttachments)
        try container.encode(retentionDays, forKey: .retentionDays)
        try container.encodeIfPresent(maxMegabytes, forKey: .maxMegabytes)
    }
}
