import XCTest
@testable import Faders

final class UpdateCheckerTests: XCTestCase {
    func testNumericVersionOrdering() {
        XCTAssertTrue(UpdateChecker.isVersion("1.0.1", newerThan: "1.0.0"))
        XCTAssertTrue(UpdateChecker.isVersion("1.10.0", newerThan: "1.9.3"))
        XCTAssertTrue(UpdateChecker.isVersion("2.0", newerThan: "1.99.99"))
        XCTAssertFalse(UpdateChecker.isVersion("1.0.0", newerThan: "1.0.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.0", newerThan: "1.10.0"))
    }
}
