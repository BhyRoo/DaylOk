import Foundation
import Compression

/// Minimal ZIP writer — an .xlsx file is a ZIP of XML parts.
///
/// Writing the container here (rather than shelling out or taking a
/// dependency) keeps the export path pure Swift, offline and testable.
/// Entries are deflated with the system `Compression` framework and fall back
/// to stored when compression would not help.
public struct ZipArchive: Sendable {
    private struct Entry {
        let name: String
        let data: Data
        let compressed: Data
        let method: UInt16   // 0 = stored, 8 = deflate
        let crc: UInt32
    }

    private var entries: [Entry] = []
    private let modified: Date

    public init(modified: Date = Date()) {
        self.modified = modified
    }

    public mutating func add(_ text: String, as name: String) {
        add(Data(text.utf8), as: name)
    }

    public mutating func add(_ data: Data, as name: String) {
        let deflated = Self.deflate(data)
        let useDeflate = deflated.count < data.count
        entries.append(
            Entry(
                name: name,
                data: data,
                compressed: useDeflate ? deflated : data,
                method: useDeflate ? 8 : 0,
                crc: CRC32.checksum(data)
            )
        )
    }

    public func data() -> Data {
        var output = Data()
        var directory = Data()
        let (dosTime, dosDate) = Self.dosTimestamp(modified)

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let offset = UInt32(output.count)

            output.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])     // local file header
            output.appendLE(UInt16(20))                              // version needed
            output.appendLE(UInt16(0))                               // flags
            output.appendLE(entry.method)
            output.appendLE(dosTime)
            output.appendLE(dosDate)
            output.appendLE(entry.crc)
            output.appendLE(UInt32(entry.compressed.count))
            output.appendLE(UInt32(entry.data.count))
            output.appendLE(UInt16(nameBytes.count))
            output.appendLE(UInt16(0))                               // extra field length
            output.append(nameBytes)
            output.append(entry.compressed)

            directory.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])   // central directory header
            directory.appendLE(UInt16(0x031E))                       // version made by (UNIX)
            directory.appendLE(UInt16(20))
            directory.appendLE(UInt16(0))
            directory.appendLE(entry.method)
            directory.appendLE(dosTime)
            directory.appendLE(dosDate)
            directory.appendLE(entry.crc)
            directory.appendLE(UInt32(entry.compressed.count))
            directory.appendLE(UInt32(entry.data.count))
            directory.appendLE(UInt16(nameBytes.count))
            directory.appendLE(UInt16(0))                            // extra
            directory.appendLE(UInt16(0))                            // comment
            directory.appendLE(UInt16(0))                            // disk number
            directory.appendLE(UInt16(0))                            // internal attributes
            directory.appendLE(UInt32(0o100644) << 16)               // external attributes
            directory.appendLE(offset)
            directory.append(nameBytes)
        }

        let directoryOffset = UInt32(output.count)
        output.append(directory)
        output.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])          // end of central directory
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(directory.count))
        output.appendLE(directoryOffset)
        output.appendLE(UInt16(0))
        return output
    }

    // MARK: - Helpers

    private static func deflate(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let capacity = max(64, data.count + data.count / 10 + 64)
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { destination -> Int in
            data.withUnsafeBytes { source -> Int in
                guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                      let sourceBase = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_encode_buffer(
                    destinationBase, capacity,
                    sourceBase, data.count,
                    nil, COMPRESSION_ZLIB   // raw DEFLATE, which is what ZIP method 8 expects
                )
            }
        }
        guard written > 0 else { return data }
        return output.prefix(written)
    }

    /// ZIP stores timestamps in MS-DOS format.
    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, parts.year ?? 1980) - 1980
        let time = UInt16(((parts.hour ?? 0) << 11) | ((parts.minute ?? 0) << 5) | ((parts.second ?? 0) / 2))
        let dateValue = UInt16((year << 9) | ((parts.month ?? 1) << 5) | (parts.day ?? 1))
        return (time, dateValue)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
