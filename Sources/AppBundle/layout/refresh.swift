import AppKit
import Common

@MainActor
private var activeRefreshTask: Task<(), any Error>? = nil

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) {
    activeRefreshTask?.cancel()
    activeRefreshTask = Task.startUnstructured { @MainActor in
        try checkCancellation()
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
        )
    }
}

@MainActor
func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !TrayMenuModel.shared.isEnabled { return }
    let res = await Result {
        try await $refreshSessionEvent.withValue(event) {
            let nativeFocused = try await getNativeFocusedWindow(.cancellable)
            if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
            updateFocusCache(nativeFocused)

            if shouldLayoutWorkspaces && optimisticallyPreLayoutWorkspaces { try await layoutWorkspaces() }

            await refreshModel_nonCancellable()
            try await refresh()
            gcMonitors()

            updateTrayText()
            SecureInputPanel.shared.refresh()
            try await normalizeLayoutReason()
            if shouldLayoutWorkspaces { try await layoutWorkspaces() }
        }
    }
    switch res {
        case .success(()):
            #if AEROSPACE_EMBEDDED
                // Not at startup: windows still being detected would be missing from the saved world.
                if !event.isStartup { saveWorldIfChanged() }
            #endif
        case .failure(let err as CancellationError): check(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(let err): die("Illegal error: \(err)")
    }
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _: RunSessionGuard,
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    activeRefreshTask?.cancel() // Give priority to runSession
    activeRefreshTask = nil
    return try await $refreshSessionEvent.withValue(event) {
        let nativeFocused = try await getNativeFocusedWindow(.cancellable)
        if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
        updateFocusCache(nativeFocused)
        let focusBefore = focus.windowOrNil

        await refreshModel_nonCancellable()
        let result = try await body()
        await refreshModel_nonCancellable()

        let focusAfter = focus.windowOrNil

        updateTrayText()
        SecureInputPanel.shared.refresh()
        if !event.isFocusFollowsMouse { try await layoutWorkspaces() }
        if focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
    }
}

struct RunSessionGuard: Sendable {
    @MainActor
    static var isServerEnabled: RunSessionGuard? { TrayMenuModel.shared.isEnabled ? forceRun : nil }
    @MainActor
    static func isServerEnabled(orIsEnableCommand command: (any Command)?) -> RunSessionGuard? {
        command is EnableCommand ? .forceRun : .isServerEnabled
    }
    @MainActor
    static func checkServerIsEnabledOrDie(
        file: StaticString = #fileID,
        line: Int = #line,
        column: Int = #column,
        function: String = #function,
    ) -> RunSessionGuard {
        .isServerEnabled ?? dieT("server is disabled", file: file, line: line, column: column, function: function)
    }
    static let forceRun = RunSessionGuard()
    private init() {}
}

@MainActor
func refreshModel_nonCancellable() async {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        Workspace.garbageCollectUnusedWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        normalizeContainers()
    }
}

@MainActor
private func refresh() async throws {
    // Garbage collect terminated apps and windows before working with all windows
    let mapping = try await MacApp.refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    let aliveWindowIds = mapping.values.flatMap(id).toSet()

    for window in MacWindow.allWindows {
        if !aliveWindowIds.contains(window.windowId) {
            window.garbageCollect(skipClosedWindowsCache: false)
        }
    }
    for (app, windowIds) in mapping {
        for windowId in windowIds {
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app)
        }
    }
    #if AEROSPACE_EMBEDDED
        try await putBackSavedWindowsFound()
    #endif

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
}

func refreshObs(_: AXObserver, _: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    Task.startUnstructured { @MainActor in
        if !TrayMenuModel.shared.isEnabled { return }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

enum OptimalHideCorner {
    case bottomLeftCorner, bottomRightCorner
}

/// The corner of `rect`, a monitor among `rects`, to park windows in: the one where they reach
/// no other monitor (`optimal`). And the other bottom corner when that reaches none either
/// (`apart`, see `ParkedApart`), nil otherwise.
func hideCorners(of rect: Rect, among rects: [Rect]) -> (optimal: OptimalHideCorner, apart: OptimalHideCorner?) {
    let xOff = rect.width * 0.1
    let yOff = rect.height * 0.1
    // brc = bottomRightCorner
    let brc1 = rect.bottomRightCorner + CGPoint(x: 2, y: -yOff)
    let brc2 = rect.bottomRightCorner + CGPoint(x: -xOff, y: 2)
    let brc3 = rect.bottomRightCorner + CGPoint(x: 2, y: 2)

    // blc = bottomLeftCorner
    let blc1 = rect.bottomLeftCorner + CGPoint(x: -2, y: -yOff)
    let blc2 = rect.bottomLeftCorner + CGPoint(x: xOff, y: 2)
    let blc3 = rect.bottomLeftCorner + CGPoint(x: -2, y: 2)

    func contains(_ rect: Rect, _ point: CGPoint) -> Int { rect.contains(point) ? 1 : 0 }
    let important = 10

    let left = rects.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) }
    let right = rects.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
    return left < right
        ? (.bottomLeftCorner, right == 0 ? .bottomRightCorner : nil)
        : (.bottomRightCorner, left == 0 ? .bottomLeftCorner : nil)
}

@MainActor
private func layoutWorkspaces() async throws {
    #if AEROSPACE_EMBEDDED
        // The frames wait for the end of the pass, so the windows travel to new places together.
        WindowMotion.begin()
        var collecting = true
        defer { if collecting { WindowMotion.finish() } }
    #endif
    if !TrayMenuModel.shared.isEnabled {
        for workspace in Workspace.all {
            workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
            try await workspace.layoutWorkspace() // Unhide tiling windows from corner
        }
        return
    }
    let monitors = monitors
    var monitorToOptimalHideCorner: [CGPoint: OptimalHideCorner] = [:]
    #if AEROSPACE_EMBEDDED
        var monitorToApartHideCorner: [CGPoint: OptimalHideCorner] = [:]
    #endif
    for monitor in monitors {
        let corners = hideCorners(of: monitor.rect, among: monitors.map(\.rect))
        monitorToOptimalHideCorner[monitor.rect.topLeftCorner] = corners.optimal
        #if AEROSPACE_EMBEDDED
            monitorToApartHideCorner[monitor.rect.topLeftCorner] = corners.apart
        #endif
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.activeWorkspace
        #if AEROSPACE_EMBEDDED
            for window in workspace.allLeafWindowsRecursive where window.isHiddenInCorner {
                WindowMotion.returns(window.windowId)
            }
        #endif
        workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
        try await workspace.layoutWorkspace()
    }
    #if AEROSPACE_EMBEDDED
        // The windows coming on screen are sent on their way before those leaving it are
        // parked, as upstream does by setting each frame as it is laid out. Sent at the end of
        // the pass, they came after every other workspace had been parked, one window at a
        // time: with no cube to cover the switch, the wallpaper showed in between (on 57% of the
        // screen for 140 ms going from workspace 0 to A, filmed 30 Nov 2026).
        collecting = false
        WindowMotion.finish()
        let apart = ParkedApart.ids()
        let tops = ParkingHeight.tops(for: Workspace.all.filter { !$0.isVisible })
    #endif
    for workspace in Workspace.all where !workspace.isVisible {
        let corner = monitorToOptimalHideCorner[workspace.workspaceMonitor.rect.topLeftCorner] ?? .bottomRightCorner
        #if AEROSPACE_EMBEDDED
            let sizes = try await workspace.parkedSizes()
            let apartCorner = monitorToApartHideCorner[workspace.workspaceMonitor.rect.topLeftCorner]
            let top = tops[workspace.workspaceMonitor.rect.topLeftCorner]
        #endif
        for window in workspace.allLeafWindowsRecursive {
            #if AEROSPACE_EMBEDDED
                let windowCorner = apart.contains(window.windowId) ? apartCorner ?? corner : corner
                try await (window as! MacWindow).hideInCorner(windowCorner, size: sizes[window.windowId], top: top)
            #else
                try await (window as! MacWindow).hideInCorner(corner) // todo as!
            #endif
        }
    }
}

#if AEROSPACE_EMBEDDED
    /// One layout pass on its own: for the neighbours of a window the mouse resizes, and for
    /// a new window found not to go as small as its tile (`WindowMotion.has`).
    @MainActor
    func layoutWorkspacesNow() async throws {
        try await layoutWorkspaces()
    }
#endif

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
