import Foundation

public enum DomainError: Error, Equatable, LocalizedError {
    case notFound(entity: String, id: String)
    case invalidInput(String)
    case conflict(String)
    case persistence(String)

    public var errorDescription: String? {
        switch self {
        case let .notFound(entity, id): "\(entity) \(id) was not found."
        case let .invalidInput(message): message
        case let .conflict(message): message
        case let .persistence(message): "Storage error: \(message)"
        }
    }
}
