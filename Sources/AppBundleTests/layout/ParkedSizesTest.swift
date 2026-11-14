#if AEROSPACE_EMBEDDED
    @testable import AppBundle
    import XCTest

    @MainActor
    final class ParkedSizesTest: XCTestCase {
        override func setUp() async throws { setUpWorkspacesForTests() }

        func testALoneWindowGetsTheWholeWorkspace() async throws {
            let workspace = Workspace.get(byName: "a")
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer, rect: Rect(topLeftX: 0, topLeftY: 0, width: 300, height: 200))
            let rect = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes, [1: CGSize(width: rect.width, height: rect.height - 1)])
        }

        func testWindowsSideBySideShareTheWidth() async throws {
            let workspace = Workspace.get(byName: "a")
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
            TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
            let rect = workspace.workspaceMonitor.visibleRectPaddedByOuterGaps

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes[1]?.width ?? 0, rect.width / 2, accuracy: 1)
            XCTAssertEqual(sizes[2]?.width ?? 0, rect.width / 2, accuracy: 1)
            XCTAssertEqual(sizes[1]?.height, rect.height - 1)
        }

        func testFloatingWindowsKeepTheirSize() async throws {
            let workspace = Workspace.get(byName: "a")
            TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: Rect(topLeftX: 0, topLeftY: 0, width: 300, height: 200))

            let sizes = try await workspace.parkedSizes()

            XCTAssertEqual(sizes, [:])
        }

        func testLeavesTheLayoutRectsAlone() async throws {
            let workspace = Workspace.get(byName: "a")
            let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

            _ = try await workspace.parkedSizes()

            XCTAssertNil(window.lastAppliedLayoutPhysicalRect)
            XCTAssertNil(workspace.rootTilingContainer.lastAppliedLayoutPhysicalRect)
        }
    }
#endif
