#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    @MainActor
    final class AccordionPleatsTest: XCTestCase {
        private typealias Span = AccordionPleats.Span

        func testALoneWindowTakesTheWholeLength() {
            XCTAssertEqual(AccordionPleats.spans(count: 1, focus: 0, length: 1000, room: 80), [Span(offset: 0, length: 1000)])
        }

        func testTwoWindowsStayPutAndOnlyTradePlacesInFront() {
            let first = AccordionPleats.spans(count: 2, focus: 0, length: 1000, room: 80)
            let last = AccordionPleats.spans(count: 2, focus: 1, length: 1000, room: 80)

            XCTAssertEqual(first, [Span(offset: 0, length: 920), Span(offset: 80, length: 920)])
            XCTAssertEqual(last, first)
        }

        func testTheFocusedWindowInTheMiddleHasAPleatOnEachSide() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 3, focus: 1, length: 1000, room: 80),
                [Span(offset: 0, length: 840), Span(offset: 80, length: 840), Span(offset: 160, length: 840)],
            )
        }

        func testTheWindowsOnOneSideShareItsRoom() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 4, focus: 0, length: 1000, room: 80),
                [Span(offset: 0, length: 920), Span(offset: 107, length: 840), Span(offset: 133, length: 840), Span(offset: 160, length: 840)],
            )
        }

        func testTheFocusedWindowAwayFromTheEndsNeverMoves() {
            for focus in 1 ... 3 {
                XCTAssertEqual(AccordionPleats.spans(count: 5, focus: focus, length: 1000, room: 80)[focus], Span(offset: 80, length: 840))
            }
        }

        func testNoPartOfTheLengthIsLeftEmpty() {
            for count in 1 ... 6 {
                for focus in 0 ..< count {
                    let spans = AccordionPleats.spans(count: count, focus: focus, length: 1000, room: 80)
                    XCTAssertEqual(spans.map(\.offset).min(), 0, "\(count) windows, focus \(focus)")
                    XCTAssertEqual(spans.map { $0.offset + $0.length }.max(), 1000, "\(count) windows, focus \(focus)")
                }
            }
        }

        func testEveryWindowBehindShowsAPleatOfItsOwn() {
            // The windows before the focused one show their leading edge, the ones after it their
            // trailing edge, each where no window nearer the focused one covers it.
            let spans = AccordionPleats.spans(count: 6, focus: 2, length: 1000, room: 80)
            let focused = spans[2]
            for index in [0, 1] {
                let nearerStart = index == 1 ? focused.offset : spans[index + 1].offset
                XCTAssertGreaterThan(nearerStart - spans[index].offset, 0, "window \(index)")
                XCTAssertLessThanOrEqual(spans[index].offset + spans[index].length, focused.offset + focused.length)
            }
            for index in [3, 4, 5] {
                let nearerEnd = index == 3 ? focused.offset + focused.length : spans[index - 1].offset + spans[index - 1].length
                XCTAssertGreaterThan(spans[index].offset + spans[index].length - nearerEnd, 0, "window \(index)")
                XCTAssertGreaterThanOrEqual(spans[index].offset, focused.offset)
            }
        }

        func testTheRoomIsAtMostAQuarterOfTheLength() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 3, focus: 1, length: 1000, room: 600),
                [Span(offset: 0, length: 500), Span(offset: 250, length: 500), Span(offset: 500, length: 500)],
            )
        }

        func testNoRoomStacksEveryWindowOnTheFocusedOne() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 3, focus: 0, length: 1000, room: 0),
                [Span(offset: 0, length: 1000), Span(offset: 0, length: 1000), Span(offset: 0, length: 1000)],
            )
        }

        // MARK: Room

        func testTheRoomGrowsWithTheWindowsUpToTheMost() {
            let rooms = (2 ... 9).map { AccordionPleats.room(count: $0, pleat: 40, most: 120) }
            XCTAssertEqual(rooms, [40, 40, 60, 80, 100, 120, 120, 120])
        }

        func testWithTheFocusInTheMiddleEveryPleatIsThePleatWidth() {
            for count in [3, 5, 7] {
                let room = AccordionPleats.room(count: count, pleat: 40, most: 400)
                let spans = AccordionPleats.spans(count: count, focus: count / 2, length: 2000, room: room)
                let starts = spans[...(count / 2)].map(\.offset)
                XCTAssertEqual(zip(starts.dropFirst(), starts).map { $0 - $1 }, Array(repeating: 40, count: count / 2), "\(count) windows")
            }
        }

        func testNoPleatOrNoMostHidesThemAll() {
            XCTAssertEqual(AccordionPleats.room(count: 5, pleat: 0, most: 120), 0)
            XCTAssertEqual(AccordionPleats.room(count: 5, pleat: 40, most: 0), 0)
        }

        func testTheMostIsReadFromTheConfig() {
            let result = parseConfig("accordion-max-padding = 90")
            XCTAssertEqual(result.errors, [])
            XCTAssertEqual(result.config.accordionMaxPadding, 90)
        }

        // MARK: Stacking order

        func testWindowsAlreadyInOrderAreLeftAlone() {
            let raises = AccordionPleats.raises(children: [[1], [2], [3], [4], [5]], focus: 2, frontToBack: [3, 2, 4, 1, 5])
            XCTAssertEqual(raises, [])
        }

        func testAFarWindowInFrontOfANearerOneIsPutBack() {
            let raises = AccordionPleats.raises(children: [[1], [2], [3], [4]], focus: 0, frontToBack: [1, 4, 3, 2])
            XCTAssertEqual(raises, [4, 3, 2, 1])
        }

        func testAfterAJumpOnlyTheWindowsPassedOverAreRaised() {
            // Window 5 was clicked with the focus on window 2: 2, 3 and 4 now lie before it in the
            // wrong order, 1 and 6 are fine.
            let raises = AccordionPleats.raises(children: [[1], [2], [3], [4], [5], [6]], focus: 4, frontToBack: [5, 2, 3, 4, 1, 6])
            XCTAssertEqual(raises, [2, 3, 4, 5])
        }

        func testWindowsNotOnScreenAreLeftOut() {
            let raises = AccordionPleats.raises(children: [[1], [2], [3]], focus: 0, frontToBack: [1, 3])
            XCTAssertEqual(raises, [])
        }

        func testAContainerInTheAccordionIsRaisedWhole() {
            let raises = AccordionPleats.raises(children: [[1], [2, 3], [4]], focus: 0, frontToBack: [1, 4, 2, 3])
            XCTAssertEqual(raises, [4, 2, 3, 1])
        }
    }
#endif
