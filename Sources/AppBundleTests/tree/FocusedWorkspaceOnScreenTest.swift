#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    /// The workspace in focus is the one its monitor shows. After the screen was unlocked the
    /// monitor showed workspace 1 while the focus was on a window of A: the keys went to a
    /// window out of sight, and no cube turn or ⌘Tab brought A on screen (5 Dec).
    @MainActor
    final class FocusedWorkspaceOnScreenTest: XCTestCase {
        override func setUp() async throws {
            setUpWorkspacesForTests()
            forgetRememberedWorld()
        }

        override func tearDown() async throws { forgetRememberedWorld() }

        private func forgetRememberedWorld() {
            _ = savedWindowsAwaited(now: .infinity)
            resetClosedWindowsCache()
        }

        /// A window on workspace `1` and one on `A`.
        private func windows() -> (one: TestWindow, a: TestWindow) {
            (
                TestWindow.new(id: 1, parent: Workspace.get(byName: "1").rootTilingContainer),
                TestWindow.new(id: 2, parent: Workspace.get(byName: "A").rootTilingContainer),
            )
        }

        // MARK: Windows found again after the lock screen

        /// The world is remembered as a window goes, with workspace 1 on screen. Going to A
        /// changes no layout, so it stays remembered as it was, and the screen locking on A
        /// finds every window in it already. Unlocked, the windows went back with 1 on screen.
        func testWindowsFoundAgainLeaveTheFocusedWorkspaceOnScreen() async throws {
            let (one, a) = windows()
            assertTrue(one.focusWindow())
            cacheClosedWindowIfNeeded()  // a window goes while 1 is on screen
            assertTrue(a.focusWindow())
            cacheClosedWindowIfNeeded()  // the screen locks on A: all remembered already

            let restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: a)

            assertTrue(restored)
            assertEquals(focus.workspace.name, "A")
            assertEquals(mainMonitor.activeWorkspace.name, "A")
        }

        /// Each window found again puts the remembered world back, not the first alone.
        func testEveryWindowFoundAgainLeavesTheFocusedWorkspaceOnScreen() async throws {
            let (one, a) = windows()
            assertTrue(one.focusWindow())
            cacheClosedWindowIfNeeded()
            assertTrue(a.focusWindow())

            _ = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: a)
            _ = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: one)

            assertEquals(mainMonitor.activeWorkspace.name, "A")
        }

        /// The windows still go back to the workspaces they were on.
        func testWindowsFoundAgainGoBackToTheirWorkspaces() async throws {
            let (one, a) = windows()
            assertTrue(one.focusWindow())
            cacheClosedWindowIfNeeded()
            assertTrue(a.focusWindow())

            _ = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: a)

            assertEquals(Workspace.get(byName: "1").allLeafWindowsRecursive.map(\.windowId), [1])
            assertEquals(Workspace.get(byName: "A").allLeafWindowsRecursive.map(\.windowId), [2])
        }

        // MARK: Asked for while another workspace is on screen

        /// However the monitor came to show another workspace, going to the one in focus brings
        /// it on screen: the engine answered that it was focused already and left 1 there.
        func testGoingToTheFocusedWorkspaceBringsItOnScreen() async {
            let (_, a) = windows()
            assertTrue(a.focusWindow())
            assertTrue(mainMonitor.setActiveWorkspace(Workspace.get(byName: "1")))

            let result = await parseCommand("workspace A").cmdOrDie.run(.defaultEnv, .emptyStdin)

            assertEquals(result.exitCode.rawValue, 0)
            assertEquals(focus.workspace.name, "A")
            assertEquals(mainMonitor.activeWorkspace.name, "A")
        }

        /// So does focusing its window again, as following macOS's focus to it does.
        func testFocusingTheFocusedWindowBringsItsWorkspaceOnScreen() {
            let (_, a) = windows()
            assertTrue(a.focusWindow())
            assertTrue(mainMonitor.setActiveWorkspace(Workspace.get(byName: "1")))

            assertTrue(a.focusWindow())

            assertEquals(mainMonitor.activeWorkspace.name, "A")
        }

        /// On screen already, going there is still the no-op it was.
        func testGoingToTheFocusedWorkspaceOnScreenStaysANoop() async {
            let (_, a) = windows()
            assertTrue(a.focusWindow())

            let result = await parseCommand("workspace --fail-if-noop A").cmdOrDie.run(.defaultEnv, .emptyStdin)

            assertEquals(result.exitCode.rawValue, 2)
            assertEquals(mainMonitor.activeWorkspace.name, "A")
        }
    }
#endif
