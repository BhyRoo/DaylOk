import Foundation

/// Packs time intervals into the fewest lanes such that no two intervals
/// sharing a lane overlap — the layout math behind a day's Gantt-style
/// timeline (`DayTimelineView`). Pure and UI-agnostic, so the algorithm a
/// screenshot can only eyeball is also something a test can assert on.
public enum ScheduleLanePacker {
    public struct Placement<ID: Hashable & Sendable>: Hashable, Sendable {
        public let id: ID
        /// Which row to draw this interval in.
        public let lane: Int
        /// Whether this interval's time span overlaps *any* other interval's —
        /// true regardless of which lanes they landed in, since landing in
        /// different lanes is what *resolves* the overlap visually, not what
        /// defines it.
        public let hasConflict: Bool

        public init(id: ID, lane: Int, hasConflict: Bool) {
            self.id = id
            self.lane = lane
            self.hasConflict = hasConflict
        }
    }

    /// `intervals` need not be pre-sorted. Each `id` must be unique; ties in
    /// start time are placed in input order.
    public static func pack<ID: Hashable & Sendable>(
        _ intervals: [(id: ID, start: Int, end: Int)]
    ) -> [Placement<ID>] {
        let ordered = intervals.enumerated()
            .sorted { lhs, rhs in
                lhs.element.start != rhs.element.start
                    ? lhs.element.start < rhs.element.start
                    : lhs.offset < rhs.offset
            }
            .map(\.element)

        var laneEnds: [Int] = []
        var laneByID: [ID: Int] = [:]
        for interval in ordered {
            if let lane = laneEnds.firstIndex(where: { $0 <= interval.start }) {
                laneEnds[lane] = interval.end
                laneByID[interval.id] = lane
            } else {
                laneByID[interval.id] = laneEnds.count
                laneEnds.append(interval.end)
            }
        }

        return intervals.map { interval in
            let overlapsAnother = intervals.contains {
                $0.id != interval.id && interval.start < $0.end && $0.start < interval.end
            }
            return Placement(id: interval.id, lane: laneByID[interval.id] ?? 0, hasConflict: overlapsAnother)
        }
    }
}
