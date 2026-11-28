#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    final class ParkingHeightTest: XCTestCase {
        /// The laptop's bottom edge less a point, where a parked window's top is asked to.
        let bottom: CGFloat = 1168

        func testWindowsParkAtTheBottomWhileNoneIsThereYet() {
            XCTAssertEqual(ParkingHeight.top(bottom: bottom, last: nil, parked: []), 1168)
        }

        func testAllParkAsHighAsTheWindowItsAppHoldsHighest() {
            // Most apps keep a title bar's 32 points on screen, Spotify 53 and Reeder 66.
            let top = ParkingHeight.top(bottom: bottom, last: nil, parked: [1137, 1137, 1116, 1103, 1137])

            XCTAssertEqual(top, 1103)
        }

        func testTheHeightStaysOnceTheWindowHeldHighestIsBackOnScreen() {
            let last = ParkingHeight.Line(bottom: bottom, top: 1103)

            XCTAssertEqual(ParkingHeight.top(bottom: bottom, last: last, parked: [1103, 1103]), 1103)
            XCTAssertEqual(ParkingHeight.top(bottom: bottom, last: last, parked: []), 1103)
        }

        func testAWindowHeldHigherStillTakesTheRestUpWithIt() {
            let last = ParkingHeight.Line(bottom: bottom, top: 1137)

            XCTAssertEqual(ParkingHeight.top(bottom: bottom, last: last, parked: [1137, 1103]), 1103)
        }

        func testAWindowAPointOffDoesNotTakeTheRestUp() {
            // An app that puts its window a point above where it is asked each time would
            // otherwise walk every window up the screen, a point a pass.
            let last = ParkingHeight.Line(bottom: bottom, top: 1103)

            XCTAssertEqual(ParkingHeight.top(bottom: bottom, last: last, parked: [1102, 1103]), 1103)
        }

        func testAWindowFarUpTheScreenIsNotTakenForOneHeldThere() {
            XCTAssertEqual(ParkingHeight.top(bottom: bottom, last: nil, parked: [44, 1137]), 1137)
        }

        func testAnotherBottomStartsOver() {
            // The Dock came up, or the monitor is another: the height kept was for the old edge.
            let last = ParkingHeight.Line(bottom: bottom, top: 1103)

            XCTAssertEqual(ParkingHeight.top(bottom: 1100, last: last, parked: []), 1100)
            XCTAssertEqual(ParkingHeight.top(bottom: 1100, last: last, parked: [1069, 1035]), 1035)
        }

        func testAWindowIsParkedOnAMonitorWithNoMoreThanASliverOfItsWidthThere() {
            let laptop = Rect(topLeftX: 0, topLeftY: 0, width: 1800, height: 1169)

            // In the bottom right corner, and in the bottom left one.
            XCTAssertTrue(ParkingHeight.isParked(Rect(topLeftX: 1799, topLeftY: 1103, width: 1790, height: 1119), on: laptop))
            XCTAssertTrue(ParkingHeight.isParked(Rect(topLeftX: -1789, topLeftY: 1137, width: 1790, height: 1119), on: laptop))
            // On screen, and on its way to the corner.
            XCTAssertFalse(ParkingHeight.isParked(Rect(topLeftX: 5, topLeftY: 44, width: 1790, height: 1119), on: laptop))
            XCTAssertFalse(ParkingHeight.isParked(Rect(topLeftX: 1200, topLeftY: 800, width: 1790, height: 1119), on: laptop))
            // Off the monitor altogether (Zoom is parked a point further out): it shows nothing.
            XCTAssertFalse(ParkingHeight.isParked(Rect(topLeftX: 1800, topLeftY: 1169, width: 900, height: 600), on: laptop))
        }
    }
#endif
