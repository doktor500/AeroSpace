#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    @MainActor
    final class SavedWorldTest: XCTestCase {
        override func setUp() async throws {
            setUpWorkspacesForTests()
            forgetSavedWorld()
        }

        override func tearDown() async throws { forgetSavedWorld() }

        /// No saved world is being restored, and none is remembered.
        private func forgetSavedWorld() {
            _ = savedWindowsAwaited(now: .infinity)
            resetClosedWindowsCache()
        }

        /// Workspace `a`: window 1 and a container of 2 and 3. Workspace `b`: window 4 floating.
        private func savedWorld() -> SavedWorld {
            let a = Workspace.get(byName: "a")
            a.rootTilingContainer.apply {
                TestWindow.new(id: 1, parent: $0)
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                    TestWindow.new(id: 2, parent: $0)
                    TestWindow.new(id: 3, parent: $0)
                }
            }
            let b = Workspace.get(byName: "b")
            TestWindow.new(id: 4, parent: b.floatingWindowsContainer)
            return SavedWorld(
                bootTime: 1,
                focusedWorkspace: "b",
                world: FrozenWorld(
                    workspaces: [FrozenWorkspace(a), FrozenWorkspace(b)],
                    monitors: [],
                    windowIds: [1, 2, 3, 4],
                ),
                owners: [1: 10, 2: 20, 3: 20, 4: 40],
                cornerParkings: [4: SavedCornerParking(position: CGPoint(x: 0.25, y: 0.5), floatingSize: CGSize(width: 300, height: 200))],
                leastSizes: [1: CGSize(width: 720, height: 0), 2: CGSize(width: 483, height: 0)],
            )
        }

        func testRoundTripsThroughJson() throws {
            let saved = savedWorld()
            let data = try JSONEncoder().encode(saved)
            XCTAssertEqual(try JSONDecoder().decode(SavedWorld.self, from: data), saved)
        }

        func testDropsWindowsOfAppsThatAreGone() throws {
            let kept = try XCTUnwrap(savedWorld().keeping { _, pid in pid != 20 })

            XCTAssertEqual(kept.world.windowIds, [1, 4])
            XCTAssertEqual(kept.owners, [1: 10, 4: 40])
            // The container left empty goes with its windows, so window 1 is the whole tree.
            XCTAssertEqual(kept.world.workspaces[0].rootTilingNode.children.map(\.windowIds), [[1]])
            XCTAssertEqual(kept.world.workspaces[1].floatingWindows.map(\.id), [4])
            XCTAssertEqual(kept.cornerParkings.keys.sorted(), [4])
            XCTAssertEqual(kept.leastSizes, [1: CGSize(width: 720, height: 0)])
        }

        /// A world saved by a build that knew nothing of least sizes still puts its windows back.
        func testReadsAWorldSavedWithoutLeastSizes() throws {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(savedWorld())) as? [String: Any])
            XCTAssertNotNil(json.removeValue(forKey: "leastSizes"))

            let read = try JSONDecoder().decode(SavedWorld.self, from: JSONSerialization.data(withJSONObject: json))

            XCTAssertNil(read.leastSizes)
            XCTAssertEqual(read.world.windowIds, [1, 2, 3, 4])
        }

        func testNothingLeftWhenEveryAppIsGone() {
            XCTAssertNil(savedWorld().keeping { _, _ in false })
        }

        func testAWorldWithWindowsIsWorthSaving() {
            XCTAssertTrue(savedWorld().isWorthSaving(screenIsLocked: false))
        }

        /// While the screen is locked windows drop out of the workspaces, and a world written then
        /// would leave the next engine nothing to restore.
        func testNotWorthSavingWhileTheScreenIsLocked() {
            XCTAssertFalse(savedWorld().isWorthSaving(screenIsLocked: true))
        }

        /// Windows of running apps (popups, say) but none in any workspace: restoring it puts
        /// nothing back, and it would replace a world that could.
        func testNotWorthSavingWithNoWindowOnAWorkspace() {
            var saved = savedWorld()
            saved.world = FrozenWorld(workspaces: saved.world.workspaces, monitors: [], windowIds: [])
            XCTAssertFalse(saved.isWorthSaving(screenIsLocked: false))
        }

        // MARK: While windows of the saved world are still to be found

        func testASavedWorldIsBeingRestoredUntilEveryWindowOfItIsFound() {
            var restore = SavedWorldRestore(savedWorld().world, now: 100)

            for id: UInt32 in [1, 2, 3] { restore.found(id) }
            XCTAssertFalse(restore.isOver(now: 101))

            restore.found(4)
            XCTAssertTrue(restore.isOver(now: 101))
        }

        /// A window closed while no engine ran never comes: the rest are not held up for it.
        func testAWindowThatIsGoneIsNotWaitedFor() {
            var restore = SavedWorldRestore(savedWorld().world, now: 100)
            for id: UInt32 in [1, 2, 3] { restore.found(id) }

            restore.keep(only: [1, 2, 3])

            XCTAssertTrue(restore.isOver(now: 101))
        }

        /// A window the window server still has but no app shows any more would be waited for
        /// for ever, and the world never written again.
        func testWindowsAreWaitedForNoLongerThanAWhile() {
            let restore = SavedWorldRestore(savedWorld().world, now: 100)

            XCTAssertFalse(restore.isOver(now: 100 + SavedWorldRestore.patience - 1))
            XCTAssertTrue(restore.isOver(now: 100 + SavedWorldRestore.patience))
        }

        /// The left mouse button was down as the engine started: it had found the focused window
        /// alone, took its own first move of it for a drag, and forgot the saved world. Every
        /// window found once the button came up stayed on the workspace in focus (28 Nov).
        func testALayoutChangeWhileWindowsAreAwaitedKeepsTheSavedWorld() {
            restoreSavedWorld(savedWorld().world)
            for id: UInt32 in [1, 2, 4] { savedWindowFound(id) }

            resetClosedWindowsCache()  // what a drag or a command that changes the layout does

            XCTAssertTrue(closedWindowsCacheHas(3))
        }

        /// A window that is not of the saved world (a popup) closing made the engine remember
        /// the world as it was then, without the windows still to be found, in place of the
        /// saved one.
        func testAWindowClosingWhileOthersAreAwaitedKeepsTheSavedWorld() throws {
            let world = savedWorld().world
            // Window 3 is not found yet, and a popup the saved world knows nothing of is open.
            try XCTUnwrap(Window.get(byId: 3)).unbindFromParent()
            TestWindow.new(id: 9, parent: Workspace.get(byName: "a").rootTilingContainer)
            restoreSavedWorld(world)
            for id: UInt32 in [1, 2, 4] { savedWindowFound(id) }

            cacheClosedWindowIfNeeded()  // as the popup closes

            XCTAssertTrue(closedWindowsCacheHas(3))
        }

        func testOnceEveryWindowIsFoundALayoutChangeIsRememberedAgain() {
            restoreSavedWorld(savedWorld().world)
            for id: UInt32 in [1, 2, 3, 4] { savedWindowFound(id) }

            resetClosedWindowsCache()

            XCTAssertFalse(closedWindowsCacheHas(3))
        }

        func testWindowsStillAwaitedAreTheOnesNotFoundYet() {
            restoreSavedWorld(savedWorld().world, now: 100)
            savedWindowFound(2)

            XCTAssertEqual(savedWindowsAwaited(now: 101), [1, 3, 4])
            XCTAssertEqual(savedWindowsAwaited(now: 100 + SavedWorldRestore.patience), [])
        }

        /// Written then, the world as the engine has it so far would replace the one it restores
        /// from: the windows not found yet would be lost for the next engine too.
        func testNotWorthSavingWhileASavedWorldIsBeingRestored() {
            XCTAssertFalse(savedWorld().isWorthSaving(screenIsLocked: false, restoring: true))
            XCTAssertTrue(savedWorld().isWorthSaving(screenIsLocked: false, restoring: false))
        }
    }

    extension FrozenTreeNode {
        fileprivate var windowIds: [UInt32] {
            switch self {
                case .window(let w): [w.id]
                case .container(let c): c.children.flatMap(\.windowIds)
            }
        }
    }
#endif
