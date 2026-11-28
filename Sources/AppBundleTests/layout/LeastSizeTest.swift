#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    @MainActor
    final class LeastSizeTest: XCTestCase {
        override func setUp() async throws { setUpWorkspacesForTests() }

        // MARK: Sharing the room

        func testTilesWithRoomEnoughStayAsTheyAre() {
            XCTAssertEqual(fittedSizes([300, 300, 400], least: [100, 0, 400]), [300, 300, 400])
        }

        func testATileTooSmallTakesFromTheOthersByTheirShares() {
            XCTAssertEqual(fittedSizes([250, 250, 500], least: [400, 0, 0]), [400, 200, 400])
        }

        func testATileTheOthersPushUnderItsLeastIsKeptThereToo() {
            // The first needs 150 more. Taken by shares, the second would be left with 240.
            XCTAssertEqual(fittedSizes([250, 300, 450], least: [400, 280, 0]), [400, 280, 320])
        }

        func testTilesThatCannotAllFitStayAsTheyAre() {
            XCTAssertEqual(fittedSizes([250, 250, 500], least: [600, 300, 200]), [250, 250, 500])
        }

        // MARK: What a window is seen to do

        func testAWindowLargerThanAskedCannotBeSmaller() {
            let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)

            XCTAssertTrue(window.noteSize(shown: CGSize(width: 720, height: 500), asked: CGSize(width: 460, height: 500)))

            XCTAssertEqual(window.leastSize, CGSize(width: 720, height: 0))
            XCTAssertFalse(window.noteSize(shown: CGSize(width: 720, height: 500), asked: CGSize(width: 460, height: 500)))
        }

        func testAWindowOfTheSizeAskedTellsNothing() {
            let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)

            XCTAssertFalse(window.noteSize(shown: CGSize(width: 460.5, height: 499), asked: CGSize(width: 460, height: 500)))

            XCTAssertEqual(window.leastSize, .zero)
        }

        func testAWindowSeenSmallerThanItsLeastSizeCanBeSmallerAfterAll() {
            let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
            window.leastSize = CGSize(width: 720, height: 300)

            XCTAssertTrue(window.noteSize(shown: CGSize(width: 600, height: 500), asked: CGSize(width: 600, height: 500)))

            XCTAssertEqual(window.leastSize, CGSize(width: 0, height: 300))
        }

        // MARK: What a window on its way is seen to do

        func testAWindowThatKeepsItsSizeWhileAskedForLessWillNotGoSmaller() {
            var kept = KeptSize()
            let has = CGSize(width: 784, height: 1119)

            // A step every 8 ms: the first shows the size, the third that it stays.
            XCTAssertEqual(kept.kept(asked: CGSize(width: 780, height: 1119), has: has, at: 10), .zero)
            XCTAssertEqual(kept.kept(asked: CGSize(width: 775, height: 1119), has: has, at: 10.008), .zero)
            XCTAssertEqual(kept.kept(asked: CGSize(width: 768, height: 1119), has: has, at: 10.017), CGSize(width: 784, height: 0))
        }

        func testAWindowThatFollowsLateIsNotTakenToKeepItsSize() {
            var kept = KeptSize()

            // Each step it has the size of the one before: smaller every time.
            XCTAssertEqual(kept.kept(asked: CGSize(width: 770, height: 500), has: CGSize(width: 784, height: 500), at: 10), .zero)
            XCTAssertEqual(kept.kept(asked: CGSize(width: 750, height: 500), has: CGSize(width: 770, height: 500), at: 10.05), .zero)
            XCTAssertEqual(kept.kept(asked: CGSize(width: 730, height: 500), has: CGSize(width: 750, height: 500), at: 10.1), .zero)
        }

        func testAWindowThatDidAsAskedInBetweenStartsAgain() {
            var kept = KeptSize()
            let has = CGSize(width: 784, height: 500)

            XCTAssertEqual(kept.kept(asked: CGSize(width: 770, height: 500), has: has, at: 10), .zero)
            XCTAssertEqual(kept.kept(asked: has, has: has, at: 10.03), .zero)
            XCTAssertEqual(kept.kept(asked: CGSize(width: 770, height: 500), has: has, at: 10.06), .zero)
        }

        func testAWindowKeepsItsWidthWhileItsHeightDoesAsAsked() {
            var kept = KeptSize()

            XCTAssertEqual(kept.kept(asked: CGSize(width: 770, height: 1000), has: CGSize(width: 784, height: 1000), at: 10), .zero)
            XCTAssertEqual(
                kept.kept(asked: CGSize(width: 750, height: 1050), has: CGSize(width: 784, height: 1050), at: 10.05),
                CGSize(width: 784, height: 0),
            )
        }

        func testWhatAWindowKeepsOnItsWayIsTheLeastItCanBe() {
            let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
            window.leastSize = CGSize(width: 0, height: 300)

            XCTAssertTrue(window.noteKept(CGSize(width: 784, height: 0)))

            XCTAssertEqual(window.leastSize, CGSize(width: 784, height: 300))
            XCTAssertFalse(window.noteKept(CGSize(width: 784, height: 0)))
        }

        func testAWindowComesToRestAsLargeAsItWillNotGoUnder() {
            let tile = Rect(topLeftX: 604, topLeftY: 44, width: 591, height: 1119)

            let rest = tile.grown(to: CGSize(width: 784, height: 0))

            XCTAssertEqual(rest.topLeftX, 604)
            XCTAssertEqual(rest.width, 784)
            XCTAssertEqual(rest.height, 1119)
        }

        // MARK: The layout

        func testAWindowThatCannotBeThatNarrowGetsTheWidthItNeeds() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            let wide = TestWindow.new(id: 1, parent: root)
            TestWindow.new(id: 2, parent: root)
            TestWindow.new(id: 3, parent: root)
            let width = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.width
            wide.leastSize = CGSize(width: width / 2, height: 0)

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes[1]?.width ?? 0, width / 2, accuracy: 1)
            XCTAssertEqual(sizes[2]?.width ?? 0, width / 4, accuracy: 6)
            XCTAssertEqual(sizes[3]?.width ?? 0, width / 4, accuracy: 6)
            // The tiles are still wished a third each: the window may be let smaller one day.
            for child in root.children { XCTAssertEqual(child.getWeight(.h), width / 3, accuracy: 0.01) }
        }

        func testAColumnIsAsWideAsItsWidestWindowNeeds() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            let column = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
            TestWindow.new(id: 1, parent: column)
            let wide = TestWindow.new(id: 2, parent: column)
            TestWindow.new(id: 3, parent: root)
            let width = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.width
            wide.leastSize = CGSize(width: width * 0.75, height: 0)

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes[1]?.width ?? 0, width * 0.75, accuracy: 1)
            XCTAssertEqual(sizes[2]?.width ?? 0, width * 0.75, accuracy: 1)
            XCTAssertEqual(sizes[3]?.width ?? 0, width * 0.25, accuracy: 6)
        }

        func testARowIsAsWideAsItsWindowsNeedTogether() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            root.changeOrientation(.v)
            let row = TilingContainer.newHTiles(parent: root, adaptiveWeight: 1)
            let tall = TestWindow.new(id: 1, parent: row)
            TestWindow.new(id: 2, parent: row)
            TestWindow.new(id: 3, parent: root)
            let height = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.height - 1
            tall.leastSize = CGSize(width: 0, height: height * 0.75)

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes[1]?.height ?? 0, height * 0.75, accuracy: 1)
            XCTAssertEqual(sizes[2]?.height ?? 0, height * 0.75, accuracy: 1)
            XCTAssertEqual(sizes[3]?.height ?? 0, height * 0.25, accuracy: 6)
        }

        // MARK: Resizing

        func testAResizeStopsWhereTheWindowBesideCannotGoNarrower() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            let grown = TestWindow.new(id: 1, parent: root)
            let beside = TestWindow.new(id: 2, parent: root)
            let width = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.width
            beside.leastSize = CGSize(width: width * 0.4, height: 0)
            _ = try await workspace.parkedSizes()
            _ = grown.focusWindow()

            // Asked for far more than the window beside lets it have.
            await parseCommand("resize width +\(Int(width * 0.4))").cmdOrDie.run(.defaultEnv, .emptyStdin)
            await parseCommand("resize width +\(Int(width * 0.4))").cmdOrDie.run(.defaultEnv, .emptyStdin)

            XCTAssertEqual(grown.getWeight(.h), width * 0.6, accuracy: 6)
            XCTAssertEqual(beside.getWeight(.h), width * 0.4, accuracy: 6)
        }

        func testAResizeBackMovesAtOnceAfterOneThatWentNoFurther() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            let grown = TestWindow.new(id: 1, parent: root)
            let beside = TestWindow.new(id: 2, parent: root)
            let width = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.width
            beside.leastSize = CGSize(width: width * 0.4, height: 0)
            _ = try await workspace.parkedSizes()
            _ = grown.focusWindow()
            for _ in 0 ..< 10 { await parseCommand("resize width +50").cmdOrDie.run(.defaultEnv, .emptyStdin) }
            let before = try await workspace.parkedSizes()[1]?.width ?? 0

            await parseCommand("resize width -50").cmdOrDie.run(.defaultEnv, .emptyStdin)

            let after = try await workspace.parkedSizes()[1]?.width ?? 0
            XCTAssertEqual(before - after, 50, accuracy: 2)
        }

        func testAWindowIsNotResizedUnderWhatItCanBe() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            let shrunk = TestWindow.new(id: 1, parent: root)
            TestWindow.new(id: 2, parent: root)
            let width = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.width
            shrunk.leastSize = CGSize(width: width * 0.4, height: 0)
            _ = try await workspace.parkedSizes()
            _ = shrunk.focusWindow()

            await parseCommand("resize width -\(Int(width * 0.4))").cmdOrDie.run(.defaultEnv, .emptyStdin)

            XCTAssertEqual(shrunk.getWeight(.h), width * 0.4, accuracy: 6)
        }

        func testWindowsThatCannotAllFitGetTheirTilesAsBefore() async throws {
            let workspace = Workspace.get(byName: "a")
            let root = workspace.rootTilingContainer
            let width = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps.width
            for id in 1 ... 2 as ClosedRange<UInt32> {
                TestWindow.new(id: id, parent: root).leastSize = CGSize(width: width * 0.75, height: 0)
            }

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes[1]?.width ?? 0, width / 2, accuracy: 6)
            XCTAssertEqual(sizes[2]?.width ?? 0, width / 2, accuracy: 6)
        }
    }
#endif
