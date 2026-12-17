import XCTest
@testable import DifKit

final class WindowTests: XCTestCase {
    /// macOS 26's toolbar takes the clicks meant for the headers under it (#79 on 26.0, #107 on 26.1); other
    /// versions keep the toolbar.
    func testOnlyMacOS26GoesWithoutTheToolbar() {
        func takes(_ major: Int, _ minor: Int, _ patch: Int = 0) -> Bool {
            AppDelegate.toolbarTakesClicks(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
        }
        XCTAssertTrue(takes(26, 0))
        XCTAssertTrue(takes(26, 0, 1))
        XCTAssertTrue(takes(26, 1))
        XCTAssertTrue(takes(26, 4, 1))
        XCTAssertFalse(takes(15, 7))
        XCTAssertFalse(takes(27, 0, 1))
    }
}
