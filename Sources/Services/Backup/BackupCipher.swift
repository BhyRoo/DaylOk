import CommonCrypto
import CryptoKit
import Foundation
import Security
import Domain

/// Encrypts one file with a password: PBKDF2 for the key, AES-GCM in pieces,
/// so a large backup never has to fit in memory. The manifest stays readable,
/// because old copies must be recognised without the password.
enum BackupCipher {
    static let fileExtension = "kynoraencrypted"
    private static let magic = Data("KYNORAENC1".utf8)
    private static let pieceSize = 4 << 20
    /// Tag and nonce around every piece.
    private static let overhead = 28

    private struct Header: Codable {
        var manifest: BackupPackage.Manifest
        var salt: Data
        var rounds: Int
    }

    static func encrypt(_ source: URL, to destination: URL, password: String, manifest: BackupPackage.Manifest, rounds: Int = 600_000) throws {
        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else {
            throw DomainError.persistence("The backup could not be encrypted.")
        }
        let key = try key(password, salt: salt, rounds: rounds)
        let header = try JSONEncoder().encode(Header(manifest: manifest, salt: salt, rounds: rounds))

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw DomainError.persistence("The backup could not be written.")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.write(contentsOf: magic + UInt32(header.count).bytes + header)

        var piece = try input.read(upToCount: pieceSize) ?? Data()
        var index: UInt32 = 0
        while true {
            let next = try input.read(upToCount: pieceSize) ?? Data()
            // Position and "last" are part of the seal, so pieces cannot be
            // reordered or cut off unnoticed.
            let sealed = try AES.GCM.seal(piece, using: key, authenticating: header + index.bytes + [next.isEmpty ? 1 : 0])
            guard let combined = sealed.combined else { throw DomainError.persistence("The backup could not be encrypted.") }
            try output.write(contentsOf: UInt32(combined.count).bytes + combined)
            if next.isEmpty { return }
            piece = next
            index += 1
        }
    }

    static func decrypt(_ source: URL, to destination: URL, password: String) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let (header, headerData) = try readHeader(input)
        let key = try key(password, salt: header.salt, rounds: header.rounds)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw DomainError.persistence("There is no room to open the backup.")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var index: UInt32 = 0
        var size = try readLength(input)
        while let current = size {
            guard current <= pieceSize + overhead, let sealed = try input.read(upToCount: current), sealed.count == current else { throw damaged }
            size = try readLength(input)
            let piece: Data
            do {
                piece = try AES.GCM.open(.init(combined: sealed), using: key, authenticating: headerData + index.bytes + [size == nil ? 1 : 0])
            } catch {
                throw index == 0 ? DomainError.invalidInput("The password is not right, or the backup is damaged.") : damaged
            }
            try output.write(contentsOf: piece)
            index += 1
        }
        guard index > 0 else { throw damaged }
    }

    static func manifest(of url: URL) -> BackupPackage.Manifest? {
        guard url.pathExtension == fileExtension, let input = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? input.close() }
        return try? readHeader(input).0.manifest
    }

    private static var damaged: DomainError { .invalidInput("The backup is damaged or incomplete.") }

    private static func readHeader(_ input: FileHandle) throws -> (Header, Data) {
        guard try input.read(upToCount: magic.count) == magic, let size = try readLength(input), size < 100_000,
              let data = try input.read(upToCount: size), let header = try? JSONDecoder().decode(Header.self, from: data),
              (100_000...10_000_000).contains(header.rounds)
        else { throw DomainError.invalidInput("That file is not a Kynora backup.") }
        return (header, data)
    }

    private static func readLength(_ input: FileHandle) throws -> Int? {
        guard let data = try input.read(upToCount: 4), !data.isEmpty else { return nil }
        guard data.count == 4 else { throw damaged }
        return data.reduce(0) { $0 << 8 | Int($1) }
    }

    private static func key(_ password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        // The same letters typed on another keyboard must give the same key.
        let password = password.precomposedStringWithCanonicalMapping
        var key = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count, [UInt8](salt), salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, key.count
        )
        guard status == kCCSuccess else { throw DomainError.persistence("The password could not be used.") }
        return SymmetricKey(data: key)
    }
}

private extension UInt32 {
    var bytes: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
}

/// Keeps the backup password.
public protocol PasswordStoring: Sendable {
    func password() throws -> String?
    /// `nil` forgets it.
    func save(_ password: String?) throws
}

public struct KeychainPasswordStore: PasswordStoring {
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.kynora.app.backup", kSecAttrAccount: "backup password"]
    }

    public init() {}

    public func password() throws -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(Self.query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw DomainError.persistence("Kynora could not read the backup password from the Keychain. Set it again in Settings → Backup.")
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func save(_ password: String?) throws {
        SecItemDelete(Self.query as CFDictionary)
        guard let password else { return }
        let status = SecItemAdd(Self.query.merging([kSecValueData: Data(password.utf8)]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw DomainError.persistence("The password could not be saved in the Keychain (\(status)).") }
    }
}

/// For tests and example data.
public final class MemoryPasswordStore: PasswordStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    public init() {}

    public func password() throws -> String? { lock.withLock { value } }
    public func save(_ password: String?) throws { lock.withLock { value = password } }
}
