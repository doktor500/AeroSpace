#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    final class ParkedApartTest: XCTestCase {
        let laptop = Rect(topLeftX: 0, topLeftY: 0, width: 1800, height: 1169)

        func testOneMonitorParksApartInTheOtherBottomCorner() {
            let corners = hideCorners(of: laptop, among: [laptop])

            XCTAssertEqual(corners.optimal, .bottomRightCorner)
            XCTAssertEqual(corners.apart, .bottomLeftCorner)
        }

        func testNoCornerApartWhereAWindowWouldReachTheNextMonitor() {
            let right = Rect(topLeftX: 1800, topLeftY: 0, width: 1800, height: 1169)

            let corners = hideCorners(of: laptop, among: [laptop, right])

            XCTAssertEqual(corners.optimal, .bottomLeftCorner)
            XCTAssertNil(corners.apart)
        }

        func testTheListGivesOneWindowIdALine() {
            XCTAssertEqual(ParkedApart.parse("117\n81314\n"), [117, 81314])
            XCTAssertEqual(ParkedApart.parse(""), [])
        }
    }
#endif
