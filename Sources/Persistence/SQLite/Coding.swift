import Foundation
import Domain

/// JSON helpers for the few columns that hold structured values
/// (recurrence rules, settings). Everything else is a plain column.
enum JSONCoding {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func encode<T: Encodable>(_ value: T) throws -> String {
        guard let string = String(data: try encoder.encode(value), encoding: .utf8) else {
            throw DomainError.persistence("Could not encode \(T.self).")
        }
        return string
    }

    static func decode<T: Decodable>(_ type: T.Type, from string: String?) -> T? {
        guard let string, let data = string.data(using: .utf8) else { return nil }
        return try? decoder.decode(type, from: data)
    }
}
