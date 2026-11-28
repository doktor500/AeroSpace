#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    final class FocusHoldTest: XCTestCase {
        func testHoldsUntilTheTimeWritten() {
            XCTAssertTrue(FocusHold.holds("1000.5\n", at: 1000))
            XCTAssertFalse(FocusHold.holds("1000.5\n", at: 1000.5))
            XCTAssertFalse(FocusHold.holds("1000.5\n", at: 1001))
        }

        func testNothingWrittenHoldsNothing() {
            XCTAssertFalse(FocusHold.holds("", at: 1000))
            XCTAssertFalse(FocusHold.holds("soon", at: 1000))
        }

        func testATimeFarAheadHoldsNothing() {
            // Written before the clock went back: it would hold the focus for a minute.
            XCTAssertFalse(FocusHold.holds("1060", at: 1000))
        }
    }
#endif
