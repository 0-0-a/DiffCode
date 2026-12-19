import XCTest
@testable import DifKit

final class TerminalActivityTests: XCTestCase {
    /// An agent that finished its task keeps running but goes quiet: its light should stop breathing.
    func testAProgramIsAtWorkWhileItPrintsByItselfAndWaitingOnceQuiet() {
        var activity = TerminalActivity()
        XCTAssertFalse(activity.isRecent(at: 100))
        // A key and the echo right after it: not work.
        activity.poke(at: 100)
        XCTAssertFalse(activity.printed(at: 100.04))
        XCTAssertFalse(activity.isRecent(at: 100.05))
        // Printing on its own (a spinner, a timer): at work, until it has been quiet a while.
        XCTAssertTrue(activity.printed(at: 101.5))
        XCTAssertTrue(activity.isRecent(at: 101.6))
        activity.printed(at: 103)
        XCTAssertTrue(activity.isRecent(at: 105.4))
        XCTAssertFalse(activity.isRecent(at: 105.6))
    }
}
