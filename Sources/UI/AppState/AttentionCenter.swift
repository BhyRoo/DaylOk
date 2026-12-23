import Foundation
import Domain
import Services

/// The bell's state: what needs attention and what the user already saw.
@MainActor
@Observable
public final class AttentionCenter {
    private static let seenKey = "attentionSeen"

    public private(set) var items: [AttentionItem] = []
    /// Calendar events that appeared, moved or were cancelled.
    public private(set) var incoming: [IncomingEvent] = []
    private var seen: Set<String>
    /// Entries that were new when the list was opened; they keep their dot
    /// until it closes, while the badge clears at once.
    public private(set) var highlighted: Set<String> = []
    @ObservationIgnored private let remembersSeen: Bool

    init(remembersSeen: Bool) {
        self.remembersSeen = remembersSeen
        seen = remembersSeen ? Set(UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []) : []
    }

    /// The number on the bell.
    public var unseenCount: Int { ids.count { !seen.contains($0) } }

    public var count: Int { items.count + incoming.count }

    private var ids: [String] { items.map(\.id) + incoming.map(\.id) }

    public func items(in section: AttentionItem.Section) -> [AttentionItem] {
        items.filter { $0.kind.section == section }
    }

    func reload(_ app: AppModel) async {
        // Refreshed every 30 seconds; a failure here shows up as an error the
        // next time the user does anything, not as an alert out of nowhere.
        guard let fresh = try? await app.environment.attention.items(), !Task.isCancelled else { return }
        if fresh != items { items = fresh }
        if let fresh = try? await app.environment.calendarInbox.items(), !Task.isCancelled, fresh != incoming { incoming = fresh }
        if app.router.isAttentionPresented { markSeen() }
    }

    func opened() {
        highlighted = Set(ids).subtracting(seen)
        markSeen()
    }

    func markAllSeen() {
        highlighted = []
        markSeen()
    }

    private func markSeen() {
        // Replaced rather than added to, so entries that are gone are forgotten.
        let current = Set(ids)
        guard seen != current else { return }
        seen = current
        if remembersSeen { UserDefaults.standard.set(Array(current), forKey: Self.seenKey) }
    }
}
