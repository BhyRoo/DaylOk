import Foundation
import Testing
@testable import Domain

@Suite("Schedule lane packing")
struct ScheduleLanePackerTests {
    @Test("Sequential intervals all land in one lane with no conflicts")
    func sequentialStaysInOneLane() {
        let placements = ScheduleLanePacker.pack([
            (id: "a", start: 0, end: 60),
            (id: "b", start: 60, end: 120),
            (id: "c", start: 120, end: 180),
        ])
        #expect(placements.allSatisfy { $0.lane == 0 })
        #expect(placements.allSatisfy { !$0.hasConflict })
    }

    @Test("Two overlapping intervals are placed in separate lanes and both flagged")
    func overlapSplitsIntoLanes() {
        let placements = ScheduleLanePacker.pack([
            (id: "restore", start: 0, end: 120),   // 09:30–11:30 style span
            (id: "fix", start: 90, end: 180),       // overlaps the last 30 minutes
        ])
        let byID = Dictionary(uniqueKeysWithValues: placements.map { ($0.id, $0) })
        #expect(byID["restore"]?.hasConflict == true)
        #expect(byID["fix"]?.hasConflict == true)
        #expect(byID["restore"]?.lane != byID["fix"]?.lane)
    }

    @Test("A third interval that only touches one of the first two still conflicts, but a lane is reused once free")
    func chainedOverlapReusesFreedLane() {
        let placements = ScheduleLanePacker.pack([
            (id: "a", start: 0, end: 100),
            (id: "b", start: 50, end: 150),   // overlaps A only
            (id: "c", start: 160, end: 200),  // starts after both — can reuse A's lane
        ])
        let byID = Dictionary(uniqueKeysWithValues: placements.map { ($0.id, $0) })
        #expect(byID["a"]?.hasConflict == true)
        #expect(byID["b"]?.hasConflict == true)
        #expect(byID["c"]?.hasConflict == false)
        // C starts after A has ended, so it can reuse A's now-free lane rather
        // than opening a third one.
        #expect(byID["c"]?.lane == byID["a"]?.lane)
        #expect(Set(placements.map(\.lane)).count == 2)
    }

    @Test("Three mutually overlapping intervals need three lanes")
    func tripleOverlapNeedsThreeLanes() {
        let placements = ScheduleLanePacker.pack([
            (id: "a", start: 0, end: 90),
            (id: "b", start: 30, end: 120),
            (id: "c", start: 60, end: 150),
        ])
        #expect(Set(placements.map(\.lane)).count == 3)
        #expect(placements.allSatisfy { $0.hasConflict })
    }

    @Test("Touching but not overlapping intervals (back-to-back) do not conflict")
    func adjacentIntervalsDoNotConflict() {
        let placements = ScheduleLanePacker.pack([
            (id: "a", start: 0, end: 60),
            (id: "b", start: 60, end: 120), // starts exactly when A ends
        ])
        #expect(placements.allSatisfy { !$0.hasConflict })
        #expect(placements.allSatisfy { $0.lane == 0 })
    }

    @Test("Input order doesn't affect the result for already-sorted or shuffled intervals")
    func orderIndependent() {
        let inOrder = ScheduleLanePacker.pack([
            (id: "a", start: 0, end: 60),
            (id: "b", start: 30, end: 90),
        ])
        let shuffled = ScheduleLanePacker.pack([
            (id: "b", start: 30, end: 90),
            (id: "a", start: 0, end: 60),
        ])
        #expect(Set(inOrder.map(\.hasConflict)) == Set(shuffled.map(\.hasConflict)))
        #expect(inOrder.count == shuffled.count)
    }
}
