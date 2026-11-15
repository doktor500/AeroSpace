@testable import AppBundle
import Common
import XCTest

@MainActor
final class JoinWithCommandTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testMoveIn() async {
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 0, parent: $0)
            assertEquals(TestWindow.new(id: 1, parent: $0).focusWindow(), true)
            TestWindow.new(id: 2, parent: $0)
        }

        await parseCommand("join-with right").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(root.layoutDescription, .h_tiles([
            .window(0),
            .v_tiles([
                .window(1),
                .window(2),
            ]),
        ]))
    }

    #if AEROSPACE_EMBEDDED
        /// The column's two windows, joined, go side by side in the room the column had. Folded
        /// back into a column by the normalizations, the join would change nothing.
        func testJoinTheTwoWindowsOfAColumn() async {
            config.enableNormalizationFlattenContainers = true
            config.enableNormalizationOppositeOrientationForNestedContainers = true
            let workspace = Workspace.get(byName: name)
            workspace.rootTilingContainer.apply {
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 6, index: INDEX_BIND_LAST).apply {
                    TestWindow.new(id: 1, parent: $0)
                    assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                }
                TestWindow.new(id: 3, parent: $0, adaptiveWeight: 4)
            }

            await parseCommand("join-with up").cmdOrDie.run(.defaultEnv, .emptyStdin)
            workspace.normalizeContainers()
            let root = workspace.rootTilingContainer
            assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
            assertEquals(root.children.map { $0.getWeight(.h) }, [3, 3, 4])
            assertEquals(focus.windowOrNil?.windowId, 2)
        }

        func testJoinTheTwoWindowsOfAColumn_fromTheUpperOne() async {
            config.enableNormalizationFlattenContainers = true
            config.enableNormalizationOppositeOrientationForNestedContainers = true
            let workspace = Workspace.get(byName: name)
            workspace.rootTilingContainer.apply {
                TestWindow.new(id: 0, parent: $0)
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                    assertEquals(TestWindow.new(id: 1, parent: $0).focusWindow(), true)
                    TestWindow.new(id: 2, parent: $0)
                }
            }

            await parseCommand("join-with down").cmdOrDie.run(.defaultEnv, .emptyStdin)
            workspace.normalizeContainers()
            assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([.window(0), .window(1), .window(2)]))
        }

        /// A row above the window joins it as it lies: its windows keep their order and their share.
        func testJoinTheRowAboveInAColumn() async {
            config.enableNormalizationFlattenContainers = true
            config.enableNormalizationOppositeOrientationForNestedContainers = true
            let workspace = Workspace.get(byName: name)
            workspace.rootTilingContainer.apply {
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 8, index: INDEX_BIND_LAST).apply {
                    TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                        TestWindow.new(id: 1, parent: $0, adaptiveWeight: 1)
                        TestWindow.new(id: 2, parent: $0, adaptiveWeight: 3)
                    }
                    assertEquals(TestWindow.new(id: 3, parent: $0).focusWindow(), true)
                }
                TestWindow.new(id: 4, parent: $0, adaptiveWeight: 8)
            }

            await parseCommand("join-with up").cmdOrDie.run(.defaultEnv, .emptyStdin)
            workspace.normalizeContainers()
            let root = workspace.rootTilingContainer
            assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3), .window(4)]))
            assertEquals(root.children.map { $0.getWeight(.h) }, [1, 3, 4, 8])
        }

        /// The pair keeps the room the two had, and the others stay as they are.
        func testAJoinedPairKeepsItsRoom() async {
            let root = Workspace.get(byName: name).rootTilingContainer.apply {
                TestWindow.new(id: 1, parent: $0, adaptiveWeight: 3)
                assertEquals(TestWindow.new(id: 2, parent: $0, adaptiveWeight: 3).focusWindow(), true)
                TestWindow.new(id: 3, parent: $0, adaptiveWeight: 4)
            }

            await parseCommand("join-with left").cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(root.layoutDescription, .h_tiles([.v_tiles([.window(1), .window(2)]), .window(3)]))
            assertEquals(root.children.map { $0.getWeight(.h) }, [6, 4])
        }

        /// Joined upwards and then to the left, the windows are back where they were.
        func testJoinUpThenLeftGivesTheColumnBack() async {
            config.enableNormalizationFlattenContainers = true
            config.enableNormalizationOppositeOrientationForNestedContainers = true
            let workspace = Workspace.get(byName: name)
            workspace.rootTilingContainer.apply {
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 6, index: INDEX_BIND_LAST).apply {
                    TestWindow.new(id: 1, parent: $0)
                    assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                }
                TestWindow.new(id: 3, parent: $0, adaptiveWeight: 4)
            }

            await parseCommand("join-with up").cmdOrDie.run(.defaultEnv, .emptyStdin)
            workspace.normalizeContainers()
            await parseCommand("join-with left").cmdOrDie.run(.defaultEnv, .emptyStdin)
            workspace.normalizeContainers()
            let root = workspace.rootTilingContainer
            assertEquals(root.layoutDescription, .h_tiles([.v_tiles([.window(1), .window(2)]), .window(3)]))
            assertEquals(root.children.map { $0.getWeight(.h) }, [6, 4])
        }

        /// A window that comes out of a column has no room of its own to bring: the column keeps it.
        func testAWindowFromAColumnBringsNoRoom() async {
            config.enableNormalizationFlattenContainers = true
            config.enableNormalizationOppositeOrientationForNestedContainers = true
            let workspace = Workspace.get(byName: name)
            workspace.rootTilingContainer.apply {
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 6, index: INDEX_BIND_LAST).apply {
                    TestWindow.new(id: 1, parent: $0)
                    assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                }
                TestWindow.new(id: 3, parent: $0, adaptiveWeight: 4)
            }

            await parseCommand("join-with right").cmdOrDie.run(.defaultEnv, .emptyStdin)
            workspace.normalizeContainers()
            let root = workspace.rootTilingContainer
            assertEquals(root.layoutDescription, .h_tiles([.window(1), .v_tiles([.window(2), .window(3)])]))
            assertEquals(root.children.map { $0.getWeight(.h) }, [6, 4])
        }
    #endif

    func testJoinTheTwoWindowsOfTheRoot() async {
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
        }

        await parseCommand("join-with left").cmdOrDie.run(.defaultEnv, .emptyStdin)
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.layoutDescription, .v_tiles([.window(1), .window(2)]))
    }

    func testJoinTheTwoWindowsOfAColumn_notNormalized() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 1, parent: $0)
                assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
            }
            TestWindow.new(id: 3, parent: $0)
        }

        await parseCommand("join-with up").cmdOrDie.run(.defaultEnv, .emptyStdin)
        workspace.normalizeContainers()
        assertEquals(
            workspace.rootTilingContainer.layoutDescription,
            .h_tiles([.v_tiles([.h_tiles([.window(1), .window(2)])]), .window(3)]),
        )
    }
}
