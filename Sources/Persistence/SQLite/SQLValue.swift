import Foundation
import Domain

/// A value crossing the SQLite boundary. Modelling this explicitly (instead of
/// passing `Any`) keeps binding type-safe and `Sendable`.
public enum SQLValue: Hashable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
}

extension SQLValue {
    public static func int(_ value: Int) -> SQLValue { .integer(Int64(value)) }
    public static func bool(_ value: Bool) -> SQLValue { .integer(value ? 1 : 0) }
    public static func date(_ value: Date) -> SQLValue { .real(value.timeIntervalSince1970) }
    public static func date(_ value: Date?) -> SQLValue { value.map { .real($0.timeIntervalSince1970) } ?? .null }
    public static func int(_ value: Int?) -> SQLValue { value.map { .integer(Int64($0)) } ?? .null }
    public static func text(_ value: String?) -> SQLValue { value.map { .text($0) } ?? .null }
    public static func day(_ value: EpochDay?) -> SQLValue { value.map { .integer(Int64($0.value)) } ?? .null }
}

/// One result row, addressed by column name or by position.
public struct Row: Sendable {
    private let values: [String: SQLValue]
    /// Values in select-list order. Needed for expressions with no stable
    /// column name (`SELECT COUNT(*)`) and for duplicate names in joins.
    public let ordered: [SQLValue]

    public init(values: [String: SQLValue]) {
        self.values = values
        self.ordered = Array(values.values)
    }

    public init(columns: [String], values ordered: [SQLValue]) {
        var values: [String: SQLValue] = [:]
        values.reserveCapacity(columns.count)
        // First occurrence wins, matching what a reader of the SQL expects.
        for (column, value) in zip(columns, ordered) where values[column] == nil {
            values[column] = value
        }
        self.values = values
        self.ordered = ordered
    }

    public subscript(column: String) -> SQLValue { values[column] ?? .null }

    /// Value at a 0-based select-list position; `.null` when out of range.
    public subscript(index index: Int) -> SQLValue {
        ordered.indices.contains(index) ? ordered[index] : .null
    }

    public func int(_ column: String) -> Int? {
        if case let .integer(value) = self[column] { return Int(value) }
        if case let .real(value) = self[column] { return Int(value) }
        return nil
    }

    public func double(_ column: String) -> Double? {
        switch self[column] {
        case let .real(value): value
        case let .integer(value): Double(value)
        default: nil
        }
    }

    public func string(_ column: String) -> String? {
        if case let .text(value) = self[column] { return value }
        return nil
    }

    public func bool(_ column: String) -> Bool { (int(column) ?? 0) != 0 }

    public func date(_ column: String) -> Date? {
        double(column).map(Date.init(timeIntervalSince1970:))
    }

    public func day(_ column: String) -> EpochDay? {
        int(column).map(EpochDay.init)
    }

    public func requireString(_ column: String, in entity: String) throws -> String {
        guard let value = string(column) else {
            throw DomainError.persistence("\(entity): column \(column) is missing or not text.")
        }
        return value
    }

    // MARK: Typed decoding helpers (shared by every `TableMapping`)

    /// A required, typed identifier column.
    public func identifier<Subject>(_ column: String, in entity: String) throws -> Identifier<Subject> {
        Identifier(rawValue: try requireString(column, in: entity))
    }

    /// An optional, typed identifier column.
    public func identifier<Subject>(_ column: String) -> Identifier<Subject>? {
        string(column).map(Identifier.init(rawValue:))
    }

    /// A string-backed enum column, falling back when the value is missing or unknown.
    public func value<T: RawRepresentable>(_ column: String, default fallback: T) -> T where T.RawValue == String {
        string(column).flatMap(T.init(rawValue:)) ?? fallback
    }

    /// An int-backed enum column, falling back when the value is missing or unknown.
    public func value<T: RawRepresentable>(_ column: String, default fallback: T) -> T where T.RawValue == Int {
        int(column).flatMap(T.init(rawValue:)) ?? fallback
    }

    /// An optional string-backed enum column.
    public func value<T: RawRepresentable>(_ column: String, as type: T.Type = T.self) -> T? where T.RawValue == String {
        string(column).flatMap(T.init(rawValue:))
    }
}

/// Builders for `LIKE` patterns. User text must never be able to inject `%`
/// or `_` wildcards, so every literal is escaped and the SQL must say
/// `LIKE ? ESCAPE '\\'`.
public enum LikePattern {
    public static let escapeCharacter = "\\"

    public static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            if character == "\\" || character == "%" || character == "_" {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }

    /// `%text%`, with `text` matched literally.
    public static func contains(_ text: String) -> String {
        "%\(escape(text))%"
    }
}

/// A SQL statement plus its bound parameters, so a batch can be shipped into
/// the database actor as one `Sendable` value.
public struct Statement: Sendable {
    public let sql: String
    public let parameters: [SQLValue]

    public init(_ sql: String, _ parameters: [SQLValue] = []) {
        self.sql = sql
        self.parameters = parameters
    }
}
