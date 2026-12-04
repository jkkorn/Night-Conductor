import XCTest

@testable import NightConductor

final class ISOTests: XCTestCase {
    func testISOParsingHandlesBothPrecisions() {
        XCTAssertNotNil(ISO.parse("2026-06-12T05:00:00.772121+00:00")) // usage API
        XCTAssertNotNil(ISO.parse("2026-06-09T03:42:18.186Z")) // Conductor DB
    }
}

final class ISOSpaceTests: XCTestCase {
    func testParsesSpaceSeparatedTimestamp() {
        // Regression (M3): a space separator must still parse, else the
        // 48h staleness guard would be skipped.
        XCTAssertNotNil(ISO.parse("2026-06-09 03:42:18.186Z"))
        XCTAssertNotNil(ISO.parse("2026-06-09 03:42:18Z"))
    }
}
