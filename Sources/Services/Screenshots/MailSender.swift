import Foundation
import Domain

public struct MailMessage: Hashable, Sendable {
    public var recipient: String
    public var sender: String
    public var subject: String
    public var body: String
    public var attachments: [URL]
}

public protocol MailSending: Sendable {
    /// Sends the message, or leaves it open for the user to check and send.
    func deliver(_ message: MailMessage, forReview: Bool) async throws
}

/// Uses the Mail app and the accounts already set up there, so Kynora needs no
/// mail password and makes no network connection of its own.
public struct AppleMailSender: MailSending {
    public init() {}

    /// Texts arrive as arguments, never as part of the script, so nothing in a
    /// task title can run as a command.
    private static let script = """
    on run argv
        set {theRecipient, theSender, theSubject, theBody, theMode} to items 1 thru 5 of argv
        tell application "Mail"
            set m to make new outgoing message with properties {subject:theSubject, content:theBody & return, visible:(theMode is "review")}
            tell m
                make new to recipient at end of to recipients with properties {address:theRecipient}
                if theSender is not "" then set sender to theSender
                repeat with i from 6 to count of argv
                    make new attachment with properties {file name:(POSIX file (item i of argv))} at after the last paragraph of content
                end repeat
            end tell
            if theMode is not "review" then
                if (count of argv) > 5 then delay 2
                if not (send m) then error "Mail did not accept the message."
            end if
        end tell
    end run
    """

    public func deliver(_ message: MailMessage, forReview: Bool) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", Self.script, message.recipient, message.sender, message.subject, message.body, forReview ? "review" : "send",
        ] + message.attachments.map(\.path)
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            let detail = String(decoding: (try? errors.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
            // -1743: the user has not allowed Kynora to control Mail.
            throw DomainError.persistence(detail.contains("-1743")
                ? "Allow Kynora to use Mail in System Settings → Privacy & Security → Automation."
                : "Mail could not send the summary. \(detail.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

/// Keeps messages instead of sending them; for tests and snapshots.
public actor RecordingMailSender: MailSending {
    public private(set) var sent: [(message: MailMessage, forReview: Bool)] = []
    public init() {}
    public func deliver(_ message: MailMessage, forReview: Bool) async throws { sent.append((message, forReview)) }
}
