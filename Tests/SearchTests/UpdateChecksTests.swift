import Foundation
import Testing
@testable import Search

// A new Copper is found without going to Settings: when a check nobody
// asked for is due (Fork/Updates.swift).
@Suite struct UpdateChecksTests {
    @Test func dueEveryQuarterHour() {
        let now = Date()
        #expect(Updates.due(last: nil, now: now))
        #expect(!Updates.due(last: now.addingTimeInterval(-14 * 60), now: now))
        #expect(Updates.due(last: now.addingTimeInterval(-15 * 60), now: now))
        #expect(Updates.due(last: now.addingTimeInterval(3600), now: now)) // the clock was set back
    }
}
