#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    @MainActor
    final class AccordionPleatsTest: XCTestCase {
        private typealias Span = AccordionPleats.Span

        func testALoneWindowTakesTheWholeLength() {
            XCTAssertEqual(AccordionPleats.spans(count: 1, length: 1000, room: 80), [Span(offset: 0, length: 1000)])
        }

        func testEveryWindowLiesAPleatOnFromTheOneBeforeIt() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 4, length: 1000, room: 120),
                [Span(offset: 0, length: 880), Span(offset: 40, length: 880), Span(offset: 80, length: 880), Span(offset: 120, length: 880)],
            )
        }

        func testTheSecondOfSixWindowsLiesOnePleatFromTheStart() {
            // Reported on 21 Nov: with six windows the second one lay 100 pt in, the whole room
            // of its side behind the one window before it.
            let room = AccordionPleats.room(count: 6, pleat: 40, most: 120)
            XCTAssertEqual(AccordionPleats.spans(count: 6, length: 1790, room: room)[1].offset, 24)
        }

        func testTwoWindowsLieOnePleatApart() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 2, length: 1000, room: 80),
                [Span(offset: 0, length: 920), Span(offset: 80, length: 920)],
            )
        }

        func testNoPartOfTheLengthIsLeftEmpty() {
            for count in 1 ... 9 {
                let spans = AccordionPleats.spans(count: count, length: 1000, room: 120)
                XCTAssertEqual(spans.first?.offset, 0, "\(count) windows")
                XCTAssertEqual(spans.last.map { $0.offset + $0.length }, 1000, "\(count) windows")
            }
        }

        func testEveryWindowBehindShowsAPleatOfItsOwn() {
            // With any window in front, the ones before it show their leading edge and the ones
            // after it their trailing edge: each starts and ends past the one before it.
            let spans = AccordionPleats.spans(count: 7, length: 1000, room: 120)
            for (before, window) in zip(spans, spans.dropFirst()) {
                XCTAssertGreaterThan(window.offset, before.offset)
                XCTAssertGreaterThan(window.offset + window.length, before.offset + before.length)
            }
        }

        func testTheRoomIsAtMostAQuarterOfTheLength() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 3, length: 1000, room: 600),
                [Span(offset: 0, length: 750), Span(offset: 125, length: 750), Span(offset: 250, length: 750)],
            )
        }

        func testNoRoomStacksEveryWindowOnTheFocusedOne() {
            XCTAssertEqual(
                AccordionPleats.spans(count: 3, length: 1000, room: 0),
                [Span(offset: 0, length: 1000), Span(offset: 0, length: 1000), Span(offset: 0, length: 1000)],
            )
        }

        // MARK: Room

        func testTheRoomGrowsByAPleatForEveryWindowUpToTheMost() {
            let rooms = (1 ... 7).map { AccordionPleats.room(count: $0, pleat: 40, most: 120) }
            XCTAssertEqual(rooms, [0, 40, 80, 120, 120, 120, 120])
        }

        func testPastTheMostThePleatsShareIt() {
            let room = AccordionPleats.room(count: 7, pleat: 40, most: 120)
            let starts = AccordionPleats.spans(count: 7, length: 2000, room: room).map(\.offset)
            XCTAssertEqual(zip(starts.dropFirst(), starts).map { $0 - $1 }, Array(repeating: 20, count: 6))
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
            // Window 4 lies behind the rest once they are up, so it stays where it is.
            let raises = AccordionPleats.raises(children: [[1], [2], [3], [4]], focus: 0, frontToBack: [1, 4, 3, 2])
            XCTAssertEqual(raises, [3, 2, 1])
        }

        func testAfterAJumpOnlyTheWindowsPassedOverAreRaised() {
            // Window 5 was clicked with the focus on window 2: 2, 3 and 4 now lie before it in the
            // wrong order, 1 and 6 are fine. With 3 and 4 up, 2 is behind them as it should be.
            let raises = AccordionPleats.raises(children: [[1], [2], [3], [4], [5], [6]], focus: 4, frontToBack: [5, 2, 3, 4, 1, 6])
            XCTAssertEqual(raises, [3, 4, 5])
        }

        func testWindowsNotOnScreenAreLeftOut() {
            let raises = AccordionPleats.raises(children: [[1], [2], [3]], focus: 0, frontToBack: [1, 3])
            XCTAssertEqual(raises, [])
        }

        func testTheFocusedWindowIsInFrontOnceNoOtherOfTheAccordionLiesOverIt() {
            // 9 is a window of another workspace or a floating one: it does not count.
            XCTAssertTrue(AccordionPleats.focusedIsInFront(children: [[1], [2], [3]], focus: 1, frontToBack: [9, 2, 3, 1]))
        }

        func testTheFocusedWindowIsNotInFrontWhileTheOneTheFocusLeftStillIs() {
            // The engine asked for window 2, and macOS still has window 6 in front.
            XCTAssertFalse(AccordionPleats.focusedIsInFront(children: [[1], [2], [3], [4], [5], [6]], focus: 1, frontToBack: [6, 5, 4, 3, 2, 1]))
        }

        func testAnAccordionWithNoWindowOnScreenHasNothingToWaitFor() {
            XCTAssertTrue(AccordionPleats.focusedIsInFront(children: [[1], [2]], focus: 0, frontToBack: [9]))
        }

        func testAContainerInTheAccordionIsRaisedWhole() {
            let raises = AccordionPleats.raises(children: [[1], [2, 3], [4]], focus: 0, frontToBack: [1, 4, 2, 3])
            XCTAssertEqual(raises, [2, 3, 1])
        }

        // MARK: A raise showing on screen

        func testAWindowBehindGoesOverTheOnesFartherOnItsSide() {
            let children: [[UInt32]] = [[1], [2], [3], [4], [5], [6]]
            XCTAssertEqual(AccordionPleats.farther(than: 4, children: children, focus: 1), [5, 6])
            XCTAssertEqual(AccordionPleats.farther(than: 2, children: children, focus: 3), [1])
            XCTAssertEqual(AccordionPleats.farther(than: 6, children: children, focus: 1), [])
        }

        func testTheFocusedWindowGoesOverAllTheOthers() {
            XCTAssertEqual(AccordionPleats.farther(than: 2, children: [[1], [2], [3]], focus: 1), [1, 3])
        }

        func testARaiseShowsOnceTheWindowLiesInFrontOfTheOnesItGoesOver() {
            XCTAssertFalse(AccordionPleats.liesInFront(4, of: [5, 6], frontToBack: [2, 6, 5, 4, 1]))
            XCTAssertFalse(AccordionPleats.liesInFront(4, of: [5, 6], frontToBack: [2, 5, 4, 6, 1]))
            XCTAssertTrue(AccordionPleats.liesInFront(4, of: [5, 6], frontToBack: [2, 4, 5, 6, 1]))
        }

        func testWindowsNotOnScreenAreNotWaitedFor() {
            XCTAssertTrue(AccordionPleats.liesInFront(4, of: [5, 6], frontToBack: [2, 4, 5]))
            XCTAssertTrue(AccordionPleats.liesInFront(4, of: [5, 6], frontToBack: [2, 5, 6]))
        }
    }
#endif
