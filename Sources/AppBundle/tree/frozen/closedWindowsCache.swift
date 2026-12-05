import AppKit
import Common

/// First line of defence against lock screen
///
/// When you lock the screen, all accessibility API becomes unobservable (all attributes become empty, window id
/// becomes nil, etc.) which tricks AeroSpace into thinking that all windows were closed.
/// That's why every time a window dies AeroSpace caches the "entire world" (unless window is already presented in the cache)
/// so that once the screen is unlocked, AeroSpace could restore windows to where they were
@MainActor private var closedWindowsCache = FrozenWorld(workspaces: [], monitors: [], windowIds: [])

struct FrozenMonitor: Sendable, Codable, Equatable {
    let topLeftCorner: CGPoint
    let visibleWorkspace: String

    @MainActor init(_ monitor: Monitor) {
        topLeftCorner = monitor.rect.topLeftCorner
        visibleWorkspace = monitor.activeWorkspace.name
    }
}

struct FrozenWorkspace: Sendable, Codable, Equatable {
    let name: String
    let monitor: FrozenMonitor // todo drop this property, once monitor to workspace assignment migrates to TreeNode
    let rootTilingNode: FrozenContainer
    let floatingWindows: [FrozenWindow]
    let macosUnconventionalWindows: [FrozenWindow]

    @MainActor init(_ workspace: Workspace) {
        name = workspace.name
        monitor = FrozenMonitor(workspace.workspaceMonitor)
        rootTilingNode = FrozenContainer(workspace.rootTilingContainer)
        floatingWindows = workspace.floatingWindows.map(FrozenWindow.init)
        macosUnconventionalWindows =
            workspace.macOsNativeHiddenAppsWindowsContainer.children.map { FrozenWindow($0 as! Window) } +
            workspace.macOsNativeFullscreenWindowsContainer.children.map { FrozenWindow($0 as! Window) }
    }
}

@MainActor func cacheClosedWindowIfNeeded() {
    #if AEROSPACE_EMBEDDED
        // The world an earlier engine saved stays until its windows are all found again.
        if savedWorldStays(through: "a window closing") { return }
    #endif
    let allWs = Workspace.all
    let allWindowIds = allWs.flatMap { collectAllWindowIdsRecursive($0) }.toSet()
    if allWindowIds.isSubset(of: closedWindowsCache.windowIds) {
        return // already cached
    }
    closedWindowsCache = FrozenWorld(
        workspaces: allWs.map { FrozenWorkspace($0) },
        monitors: monitors.map(FrozenMonitor.init),
        windowIds: allWindowIds,
    )
}

/// Whether the cache has this window: detected again, it goes back where the cache has it.
@MainActor func closedWindowsCacheHas(_ windowId: UInt32) -> Bool {
    closedWindowsCache.windowIds.contains(windowId)
}

@MainActor func restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: Window) async throws -> Bool {
    if !closedWindowsCacheHas(newlyDetectedWindow.windowId) {
        return false
    }
    let monitors = monitors
    let topLeftCornerToMonitor = monitors.grouped { $0.rect.topLeftCorner }

    for frozenWorkspace in closedWindowsCache.workspaces {
        let workspace = Workspace.get(byName: frozenWorkspace.name)
        _ = topLeftCornerToMonitor[frozenWorkspace.monitor.topLeftCorner]?
            .singleOrNil()?
            .setActiveWorkspace(workspace)
        for frozenWindow in frozenWorkspace.floatingWindows {
            MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
        }
        for frozenWindow in frozenWorkspace.macosUnconventionalWindows { // Will get fixed by normalizations
            MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
        }
        let prevRoot = workspace.rootTilingContainer // Save prevRoot into a variable to avoid it being garbage collected earlier than needed
        let potentialOrphans = prevRoot.allLeafWindowsRecursive
        prevRoot.unbindFromParent()
        restoreTreeRecursive(frozenContainer: frozenWorkspace.rootTilingNode, parent: workspace, index: INDEX_BIND_LAST)
        for window in (potentialOrphans - workspace.rootTilingContainer.allLeafWindowsRecursive) {
            try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
        }
    }

    for monitor in closedWindowsCache.monitors {
        _ = topLeftCornerToMonitor[monitor.topLeftCorner]?
            .singleOrNil()?
            .setActiveWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
    }
    #if AEROSPACE_EMBEDDED
        keepFocusedWorkspaceOnScreen(rememberedWith: closedWindowsCache.monitors)
    #endif
    return true
}

#if AEROSPACE_EMBEDDED
    /// When the log last said a remembered world had another workspace on screen: every window
    /// found again puts that world back, and one line tells of them all.
    @MainActor private var saidFocusedWorkspaceStaysAt: TimeInterval = -.infinity

    /// The workspace in focus stays the one its monitor shows, whichever the world remembered
    /// had there (`monitors`).
    ///
    /// That world is as old as the last window that went while a window was open it did not
    /// have yet. Going to another workspace changes no layout and leaves it as it is, so it
    /// can name a workspace left long ago. The screen locked on A with a world remembered on
    /// workspace 1: unlocked, every window found again put 1 back on screen, while the focus
    /// stayed on A's window. The keys went to a window out of sight, and going to A did
    /// nothing, as A was in focus already (5 Dec).
    @MainActor private func keepFocusedWorkspaceOnScreen(rememberedWith monitors: [FrozenMonitor]) {
        let focused = focus.workspace
        if focused.isVisible { return }
        let monitor = focused.workspaceMonitor
        guard monitor.setActiveWorkspace(focused) else { return }
        let now = CACurrentMediaTime()
        if now - saidFocusedWorkspaceStaysAt > 10, !isUnitTest {
            saidFocusedWorkspaceStaysAt = now
            let remembered = monitors.first { $0.topLeftCorner == monitor.rect.topLeftCorner }?.visibleWorkspace ?? "another"
            eprint("Kept workspace \(focused.name) on screen: the window layout remembered had workspace \(remembered) there")
        }
    }
#endif

@discardableResult
@MainActor
private func restoreTreeRecursive(frozenContainer: FrozenContainer, parent: NonLeafTreeNodeObject, index: Int) -> Bool {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: frozenContainer.weight,
        frozenContainer.orientation,
        frozenContainer.layout,
        index: index,
    )

    for (index, child) in frozenContainer.children.enumerated() {
        switch child {
            case .window(let w):
                // Stop the loop if can't find the window, because otherwise all the subsequent windows will have incorrect index
                guard let window = MacWindow.get(byId: w.id) else { return false }
                window.bind(to: container, adaptiveWeight: w.weight, index: index)
            case .container(let c):
                // There is no reason to continue
                if !restoreTreeRecursive(frozenContainer: c, parent: container, index: index) { return false }
        }
    }
    return true
}

// Consider the following case:
// 1. Close window
// 2. The previous step lead to caching the whole world
// 3. Change something in the layout
// 4. Lock the screen
// 5. The cache won't be updated because all alive windows are already cached
// 6. Unlock the screen
// 7. The wrong cache is used
//
// That's why we have to reset the cache every time layout changes. The layout can only be changed by running commands
// and with mouse manipulations
@MainActor func resetClosedWindowsCache() {
    #if AEROSPACE_EMBEDDED
        // The world an earlier engine saved stays until its windows are all found again: the
        // ones still to come would have nowhere to go back to (see `SavedWorldRestore`).
        if savedWorldStays(through: "a change to the layout") { return }
    #endif
    closedWindowsCache = FrozenWorld(workspaces: [], monitors: [], windowIds: [])
}

#if AEROSPACE_EMBEDDED
    /// The world saved by an earlier engine of this login: its windows go back where they were
    /// as each one is detected again, the same way they come back after the lock screen.
    @MainActor func loadClosedWindowsCache(_ world: FrozenWorld) {
        closedWindowsCache = world
    }
#endif
