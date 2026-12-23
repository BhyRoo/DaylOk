import Foundation
import Domain

/// The on-disk form of a complete backup: a folder ending in
/// `.kynorabackup` with the database, the attachment files and a manifest.
public enum BackupPackage {
    public static let fileExtension = "kynorabackup"
    static let databaseName = "kynora.sqlite"
    static let attachmentsName = "Attachments"
    static let archiveName = "archive.json"
    static let manifestName = "manifest.json"

    struct Manifest: Codable, Sendable {
        enum Origin: String, Codable, Sendable {
            /// Made by the schedule; the only kind ever removed automatically.
            case automatic
            case manual
        }

        var app = "com.kynora.app"
        var origin: Origin
        var createdAt: Date
        var includesAttachments: Bool
        /// Holds `archive.json` with a part of the data instead of the
        /// whole database. Missing in older backups.
        var isPartial: Bool?
    }

    static func manifest(at package: URL) -> Manifest? {
        guard package.pathExtension == fileExtension,
              let data = try? Data(contentsOf: package.appendingPathComponent(manifestName)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.app == "com.kynora.app"
        else { return nil }
        return manifest
    }

    /// Needs a password to restore.
    public static func isEncrypted(_ url: URL) -> Bool { url.pathExtension == BackupCipher.fileExtension }

    /// Zips or unzips with the system tool.
    static func runDitto(_ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else { throw DomainError.persistence("The backup could not be packed or unpacked.") }
    }

    /// The database inside a backup folder, or `url` itself when it is a file.
    static func databaseURL(in url: URL) -> URL {
        isDirectory(url) ? url.appendingPathComponent(databaseName) : url
    }

    /// Copies the backup's attachment files that are not here yet.
    static func restoreAttachments(from package: URL, to root: URL) throws {
        let fileManager = FileManager.default
        let source = package.appendingPathComponent(attachmentsName)
        guard isDirectory(package), isDirectory(source) else { return }
        // One folder per task, files named by attachment id — so an existing
        // name is the same file.
        for folder in try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        where isDirectory(folder) {
            let destination = root.appendingPathComponent(folder.lastPathComponent)
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                let target = destination.appendingPathComponent(file.lastPathComponent)
                if !fileManager.fileExists(atPath: target.path) {
                    try fileManager.copyItem(at: file, to: target)
                }
            }
        }
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Total size of the files inside `package`.
    static func byteCount(of package: URL) -> Int {
        guard let files = FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let file as URL in files {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return total
    }
}
