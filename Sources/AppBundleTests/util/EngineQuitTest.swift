#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    final class EngineQuitTest: XCTestCase {
        /// Logging out, restarting or shutting down asks every app to quit with an Apple event.
        func testQuitsWhenAskedWithAQuitAppleEvent() {
            XCTAssertTrue(engineShouldQuit(appleEventId: AEEventID(kAEQuitApplication)))
        }

        /// AppKit quitting the engine on its own, as it did each time the screen was unlocked.
        func testStaysWithoutAQuitAppleEvent() {
            XCTAssertFalse(engineShouldQuit(appleEventId: nil))
        }

        func testStaysForAnotherAppleEvent() {
            XCTAssertFalse(engineShouldQuit(appleEventId: AEEventID(kAEReopenApplication)))
        }
    }
#endif
