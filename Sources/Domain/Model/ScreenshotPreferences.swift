import Foundation

/// What the owner of this Mac agreed to about periodic screenshots. Off until
/// they turn it on, and never hidden: while it is on, the menu bar says so.
public struct ScreenshotPreferences: Hashable, Codable, Sendable {
    public enum Area: String, Codable, CaseIterable, Sendable { case mainScreen, allScreens, activeWindow }

    public enum Quality: String, Codable, CaseIterable, Sendable {
        case economy, standard, sharp

        /// Longest side, in pixels.
        public var maxPixels: Int {
            switch self {
            case .economy: 1280
            case .standard: 1600
            case .sharp: 2048
            }
        }
    }

    public struct ExcludedApp: Hashable, Codable, Sendable, Identifiable {
        public var id: String { bundleID }
        public var bundleID: String
        public var name: String

        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    /// A progress summary for someone else, sent through Mail.
    public struct Email: Hashable, Codable, Sendable {
        public enum Schedule: String, Codable, CaseIterable, Sendable { case hourly, daily }

        public var isEnabled = false
        public var recipient = ""
        /// The address in Mail to send from; empty = Mail's default.
        public var sender = ""
        public var schedule = Schedule.daily
        /// Open the message in Mail instead of sending it straight away.
        public var reviewsBeforeSending = true
        public var attachesScreenshots = false

        public init() {}

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? isEnabled
            recipient = try container.decodeIfPresent(String.self, forKey: .recipient) ?? recipient
            sender = try container.decodeIfPresent(String.self, forKey: .sender) ?? sender
            schedule = (try? container.decodeIfPresent(Schedule.self, forKey: .schedule)) ?? schedule
            reviewsBeforeSending = try container.decodeIfPresent(Bool.self, forKey: .reviewsBeforeSending) ?? reviewsBeforeSending
            attachesScreenshots = try container.decodeIfPresent(Bool.self, forKey: .attachesScreenshots) ?? attachesScreenshots
        }

        /// A plain single address; anything else is not sent to.
        public var isRecipientValid: Bool {
            recipient.wholeMatch(of: /[^\s@,;<>"]+@[^\s@,;<>"]+\.[^\s@,;<>"]+/) != nil
        }
    }

    public static let minimumInterval = 5

    public var isEnabled = false
    public var intervalMinutes = 10
    public var onlyWorkingHours = true
    public var includesOvertime = false
    public var area = Area.mainScreen
    public var excludedApps: [ExcludedApp] = []
    public var quality = Quality.standard
    public var maxMegabytes = 500
    public var retentionDays = 30
    public var notifies = true
    public var notifiesWithSound = false
    public var includesInReports = true
    /// No screenshots until then.
    public var pausedUntil: Date?
    public var email = Email()

    public init() {}

    /// Key by key, like `AppSettings`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? isEnabled
        intervalMinutes = max(Self.minimumInterval, try container.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? intervalMinutes)
        onlyWorkingHours = try container.decodeIfPresent(Bool.self, forKey: .onlyWorkingHours) ?? onlyWorkingHours
        includesOvertime = try container.decodeIfPresent(Bool.self, forKey: .includesOvertime) ?? includesOvertime
        area = (try? container.decodeIfPresent(Area.self, forKey: .area)) ?? area
        excludedApps = try container.decodeIfPresent([ExcludedApp].self, forKey: .excludedApps) ?? excludedApps
        quality = (try? container.decodeIfPresent(Quality.self, forKey: .quality)) ?? quality
        maxMegabytes = try container.decodeIfPresent(Int.self, forKey: .maxMegabytes) ?? maxMegabytes
        retentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? retentionDays
        notifies = try container.decodeIfPresent(Bool.self, forKey: .notifies) ?? notifies
        notifiesWithSound = try container.decodeIfPresent(Bool.self, forKey: .notifiesWithSound) ?? notifiesWithSound
        includesInReports = try container.decodeIfPresent(Bool.self, forKey: .includesInReports) ?? includesInReports
        pausedUntil = try container.decodeIfPresent(Date.self, forKey: .pausedUntil)
        email = try container.decodeIfPresent(Email.self, forKey: .email) ?? email
    }

    public func isPaused(at now: Date) -> Bool { pausedUntil.map { $0 > now } ?? false }
}
