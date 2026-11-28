import AppKit
import Common

// The saved world is written as JSON (see `SavedWorld` below).
extension Layout: Codable {}

extension Orientation: Codable {
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
            case "h": self = .h
            case "v": self = .v
            default: throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown orientation \(raw)"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self == .h ? "h" : "v")
    }
}

#if AEROSPACE_EMBEDDED

    /// The world kept on disk so a new engine puts every window back on its workspace.
    ///
    /// Without it an engine that starts while apps are already open (Space Cube relaunched, the
    /// engine restarted after a crash) knows nothing of where the windows were, and gives them
    /// all to the workspace each monitor starts on: the first one, `0`.
    ///
    /// The world is written after each refresh session that changed it and read once at startup
    /// into the closed windows cache, which then restores each window as it is detected again.
    /// Window ids last only as long as the window, so the world is read only within the same boot,
    /// and a window counts only while the process that owned it is still running.
    struct SavedWorld: Codable, Equatable {
        var bootTime: Int
        var focusedWorkspace: String
        var world: FrozenWorld
        /// Window id to the pid of the app that owned it.
        var owners: [UInt32: Int32]
        var cornerParkings: [UInt32: SavedCornerParking]
        /// The size each window was seen not to go under (`Window.leastSize`), so a later engine
        /// need not see it again. Missing from a world an earlier build saved.
        var leastSizes: [UInt32: CGSize]? = nil
    }

    struct SavedCornerParking: Codable, Equatable {
        let position: CGPoint
        let floatingSize: CGSize?
    }

    extension SavedWorld {
        /// Whether to write this world over the one on disk. Not while the screen is locked:
        /// windows drop out of the workspaces then. Not without a window on any workspace either:
        /// restoring it would put nothing back, and it would replace a world that could.
        /// Nor while a saved world is being restored (`restoring`): the world as the engine has
        /// it so far lacks the windows still to be found, and would replace the one they are in.
        func isWorthSaving(screenIsLocked: Bool, restoring: Bool = false) -> Bool {
            !screenIsLocked && !restoring && !world.windowIds.isEmpty
        }

        /// The saved world with only the windows `isAlive` keeps, or nil when none are left.
        /// A gone window must go from the trees too: restoring a tree stops at the first window it
        /// cannot find, which would leave every window after it where startup put it.
        func keeping(_ isAlive: (_ windowId: UInt32, _ pid: Int32) -> Bool) -> SavedWorld? {
            let alive = owners.filter { isAlive($0.key, $0.value) }
            let ids = Set(alive.keys)
            let windowIds = world.windowIds.intersection(ids)
            if windowIds.isEmpty { return nil }
            var result = self
            result.owners = alive
            result.cornerParkings = cornerParkings.filter { ids.contains($0.key) }
            result.leastSizes = leastSizes?.filter { ids.contains($0.key) }
            result.world = FrozenWorld(
                workspaces: world.workspaces.map { $0.keeping(ids) },
                monitors: world.monitors,
                windowIds: windowIds,
            )
            return result
        }
    }

    extension FrozenWorkspace {
        fileprivate func keeping(_ ids: Set<UInt32>) -> FrozenWorkspace {
            FrozenWorkspace(
                name: name,
                monitor: monitor,
                rootTilingNode: rootTilingNode.keeping(ids) ?? rootTilingNode.emptied,
                floatingWindows: floatingWindows.filter { ids.contains($0.id) },
                macosUnconventionalWindows: macosUnconventionalWindows.filter { ids.contains($0.id) },
            )
        }

        init(name: String, monitor: FrozenMonitor, rootTilingNode: FrozenContainer, floatingWindows: [FrozenWindow], macosUnconventionalWindows: [FrozenWindow]) {
            self.name = name
            self.monitor = monitor
            self.rootTilingNode = rootTilingNode
            self.floatingWindows = floatingWindows
            self.macosUnconventionalWindows = macosUnconventionalWindows
        }
    }

    extension FrozenContainer {
        /// The container without the windows outside `ids`, or nil when nothing is left in it.
        fileprivate func keeping(_ ids: Set<UInt32>) -> FrozenContainer? {
            let kept: [FrozenTreeNode] = children.compactMap {
                switch $0 {
                    case .window(let w): ids.contains(w.id) ? $0 : nil
                    case .container(let c): c.keeping(ids).map(FrozenTreeNode.container)
                }
            }
            return kept.isEmpty ? nil : FrozenContainer(children: kept, layout: layout, orientation: orientation, weight: weight)
        }

        fileprivate var emptied: FrozenContainer {
            FrozenContainer(children: [], layout: layout, orientation: orientation, weight: weight)
        }

        init(children: [FrozenTreeNode], layout: Layout, orientation: Orientation, weight: CGFloat) {
            self.children = children
            self.layout = layout
            self.orientation = orientation
            self.weight = weight
        }
    }

    // MARK: While windows of the saved world are still to be found

    /// The world an earlier engine saved, while this one has not found every window of it yet.
    ///
    /// The windows go back as each is detected, out of the closed windows cache (see
    /// `loadSavedWorld`), and whatever changes the layout empties that cache. With the left
    /// mouse button down as the engine started, it found the focused window alone (new windows
    /// wait for the button to come up), took its own first move of that window for a drag, and
    /// emptied the cache: every window found after that stayed on the workspace in focus, 13 of
    /// 14, and that world was written over the saved one (28 Nov). A command that changes the
    /// layout, sent as the engine started, did the same, and so would a window that is not of
    /// the saved world closing just then.
    ///
    /// So until every window of the saved world is found again, has gone, or `patience` is
    /// over, the cache keeps that world and nothing is written over it on disk.
    struct SavedWorldRestore: Equatable {
        /// How long the windows are waited for: an app may be slow to answer, and a mouse
        /// button held down keeps new windows from being found.
        static let patience: TimeInterval = 15

        let world: FrozenWorld
        /// The windows of `world` not found yet.
        private(set) var awaited: Set<UInt32>
        private let until: TimeInterval

        init(_ world: FrozenWorld, now: TimeInterval) {
            self.world = world
            awaited = world.windowIds
            until = now + Self.patience
        }

        /// The engine has this window again, back where the world has it.
        mutating func found(_ id: UInt32) {
            awaited.remove(id)
        }

        /// Of the windows awaited, only those in `open` are there to find: one closed while no
        /// engine ran never comes.
        mutating func keep(only open: Set<UInt32>) {
            awaited.formIntersection(open)
        }

        func isOver(now: TimeInterval) -> Bool {
            awaited.isEmpty || now >= until
        }
    }

    @MainActor private var savedWorldRestore: SavedWorldRestore? = nil
    /// Whether the log already says the saved world was kept through a change (see `savedWorldStays`).
    @MainActor private var saidSavedWorldStays = false

    /// Puts `world`, saved by an earlier engine, back as its windows are detected again, and
    /// keeps it until they all are (see `SavedWorldRestore`).
    @MainActor func restoreSavedWorld(_ world: FrozenWorld, now: TimeInterval = CACurrentMediaTime()) {
        loadClosedWindowsCache(world)
        savedWorldRestore = SavedWorldRestore(world, now: now)
        saidSavedWorldStays = false
    }

    /// The windows of the saved world still to be found, none once it is restored or given up.
    @MainActor func savedWindowsAwaited(now: TimeInterval = CACurrentMediaTime()) -> Set<UInt32> {
        guard var restore = savedWorldRestore else { return [] }
        // The window server knows which are still open. Not asked in tests, whose windows it
        // does not have.
        if !isUnitTest { restore.keep(only: Set(WindowMotion.framesOnScreen(of: Array(restore.awaited)).keys)) }
        if restore.isOver(now: now), !restore.awaited.isEmpty, !isUnitTest {
            eprint("Gave up on \(restore.awaited.count) windows of the saved window layout that were not found")
        }
        savedWorldRestore = restore.isOver(now: now) ? nil : restore
        return savedWorldRestore?.awaited ?? []
    }

    /// Whether a saved world is still being restored: the world on disk stays as it is meanwhile.
    @MainActor var isRestoringSavedWorld: Bool { !savedWindowsAwaited().isEmpty }

    /// Whether the saved world stays in the cache through `what`, which would have the cache
    /// forget it: while windows of it are still to be found. The log says so the first time.
    @MainActor func savedWorldStays(through what: String) -> Bool {
        let awaited = savedWindowsAwaited()
        guard !awaited.isEmpty else { return false }
        if !saidSavedWorldStays, !isUnitTest {
            saidSavedWorldStays = true
            eprint("Kept the saved window layout through \(what): \(awaited.count) of its windows are still to be found")
        }
        return true
    }

    /// The engine has detected this window and put it back where the saved world has it.
    @MainActor func savedWindowFound(_ id: UInt32) {
        savedWorldRestore?.found(id)
    }

    /// Puts back the windows of the saved world the engine has detected but not put back: the
    /// pass that found one was cut short before it got there, and no pass looks at a window
    /// it already knows.
    @MainActor func putBackSavedWindowsFound() async throws {
        for id in savedWindowsAwaited() {
            guard let window = MacWindow.allWindowsMap[id] else { continue }
            _ = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window)
            savedWindowFound(id)
        }
    }

    // MARK: On disk

    private let savedWorldUrl = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Space Cube/engine-world.json")

    @MainActor private var lastSavedWorld: SavedWorld? = nil
    @MainActor private var pendingCornerParkings: [UInt32: (pid: Int32, parking: SavedCornerParking)] = [:]
    @MainActor private var pendingLeastSizes: [UInt32: (pid: Int32, size: CGSize)] = [:]

    /// Writes the world when it changed since the last write and is worth keeping (see
    /// `SavedWorld.isWorthSaving`).
    @MainActor func saveWorldIfChanged() {
        let windows = MacWindow.allWindows
        if windows.isEmpty { return }
        let allWs = Workspace.all
        let saved = SavedWorld(
            bootTime: bootTime(),
            focusedWorkspace: focus.workspace.name,
            world: FrozenWorld(
                workspaces: allWs.map { FrozenWorkspace($0) },
                monitors: monitors.map(FrozenMonitor.init),
                windowIds: allWs.flatMap { collectAllWindowIdsRecursive($0) }.toSet(),
            ),
            owners: Dictionary(windows.map { ($0.windowId, $0.macApp.pid) }, uniquingKeysWith: { a, _ in a }),
            cornerParkings: Dictionary(windows.compactMap { w in w.cornerParking.map { (w.windowId, $0) } }, uniquingKeysWith: { a, _ in a }),
            leastSizes: Dictionary(windows.filter { $0.leastSize != .zero }.map { ($0.windowId, $0.leastSize) }, uniquingKeysWith: { a, _ in a }),
        )
        if saved == lastSavedWorld || !saved.isWorthSaving(screenIsLocked: screenIsLocked(), restoring: isRestoringSavedWorld) { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(saved)
            try FileManager.default.createDirectory(at: savedWorldUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: savedWorldUrl, options: .atomic)
            lastSavedWorld = saved
        } catch {
            eprint("Could not save the window layout: \(error)")
        }
    }

    /// Reads the world an earlier engine of this boot saved and hands it to the closed windows
    /// cache. Returns the workspace that had focus, to start on it.
    @MainActor func loadSavedWorld() -> String? {
        guard let data = try? Data(contentsOf: savedWorldUrl) else { return nil }
        guard let saved = try? JSONDecoder().decode(SavedWorld.self, from: data) else {
            eprint("Could not read the saved window layout at \(savedWorldUrl.path)")
            return nil
        }
        guard saved.bootTime == bootTime() else {
            eprint("The saved window layout is from an earlier boot; not restoring it")
            return nil
        }
        guard let alive = saved.keeping({ _, pid in kill(pid, 0) == 0 }) else {
            eprint("No window in the saved window layout is still open; nothing to restore")
            return nil
        }
        restoreSavedWorld(alive.world)
        pendingCornerParkings = [:]
        for (id, parking) in alive.cornerParkings {
            if let pid = alive.owners[id] { pendingCornerParkings[id] = (pid, parking) }
        }
        pendingLeastSizes = [:]
        for (id, size) in alive.leastSizes ?? [:] {
            if let pid = alive.owners[id] { pendingLeastSizes[id] = (pid, size) }
        }
        lastSavedWorld = alive
        eprint("Restoring \(alive.world.windowIds.count) windows to their workspaces")
        return alive.focusedWorkspace
    }

    /// Where a window detected again had been parked, once, if the same app still owns it.
    @MainActor func takeSavedCornerParking(windowId: UInt32, pid: Int32) -> SavedCornerParking? {
        guard let pending = pendingCornerParkings.removeValue(forKey: windowId), pending.pid == pid else { return nil }
        return pending.parking
    }

    /// The least size a window detected again was seen to have, once, if the same app still owns it.
    @MainActor func takeSavedLeastSize(windowId: UInt32, pid: Int32) -> CGSize? {
        guard let pending = pendingLeastSizes.removeValue(forKey: windowId), pending.pid == pid else { return nil }
        return pending.size
    }

    private func screenIsLocked() -> Bool {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId { return true }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    private func bootTime() -> Int {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard unsafe sysctl(&mib, 2, &time, &size, nil, 0) == 0 else { return 0 }
        return time.tv_sec
    }
#endif
