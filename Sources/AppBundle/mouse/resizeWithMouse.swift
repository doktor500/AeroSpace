import AppKit
import Common

@MainActor
private var resizeWithMouseTask: Task<(), any Error>? = nil

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let windowId = ax.containingWindowId()
    Task.startUnstructured { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        #if AEROSPACE_EMBEDDED
            if let windowId, let window = Window.get(byId: windowId), MouseResizeFollow.takes(window) { return }
            // The neighbours of a window the mouse resizes tell of every step they take.
            if MouseResizeFollow.isFollowing { return }
        #endif
        guard let windowId, let window = Window.get(byId: windowId), try await isManipulatedWithMouse(window) else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        #if AEROSPACE_EMBEDDED
            if MouseResizeFollow.takes(window) { return }
            // The session that finds the mouse resizing the window is on its way: the mouse's
            // next step does not start it again, or it would never get there.
            if resizeWithMouseIsStarting { return }
            resizeWithMouseIsStarting = true
        #endif
        resizeWithMouseTask?.cancel()
        resizeWithMouseTask = Task.startUnstructured { @MainActor in
            #if AEROSPACE_EMBEDDED
                defer { resizeWithMouseIsStarting = false }
            #endif
            try checkCancellation()
            try await runLightSession(.ax(notif), token) {
                try await resizeWithMouse(window)
            }
        }
    }
}

@MainActor
func resetManipulatedWithMouseIfPossible() async throws {
    if currentlyManipulatedWithMouseWindowId != nil {
        currentlyManipulatedWithMouseWindowId = nil
        for workspace in Workspace.all {
            workspace.resetResizeWeightBeforeResizeRecursive()
        }
        scheduleCancellableCompleteRefreshSession(.resetManipulatedWithMouse, optimisticallyPreLayoutWorkspaces: true)
    }
}

private let adaptiveWeightBeforeResizeWithMouseKey = TreeNodeUserDataKey<CGFloat>(key: "adaptiveWeightBeforeResizeWithMouseKey")

@MainActor
private func resizeWithMouse(_ window: Window) async throws { // todo cover with tests
    resetClosedWindowsCache()
    switch window.windowParentCases {
        case .unbound: return
        case .floatingWindowsContainer, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
             .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Nothing to do for floating, or unconventional windows
        case .tilingContainer:
            guard let rect = try await window.getAxRect(.cancellable) else { return }
            guard let lastAppliedLayoutRect = window.lastAppliedLayoutPhysicalRect else { return }
            // 5 pixels should be enough to fight with accumulated floating precision error
            applyMouseResize(window, rect, since: lastAppliedLayoutRect, slack: 5)
    }
}

/// Gives the neighbours of `window` the room the mouse leaves them, with the window at `rect`
/// and laid out at `lastAppliedLayoutRect` before. An edge less than `slack` from where it
/// was laid out is taken not to have moved.
@MainActor
private func applyMouseResize(_ window: Window, _ rect: Rect, since lastAppliedLayoutRect: Rect, slack: CGFloat) {
    let (lParent, lOwnIndex) = window.closestParent(hasChildrenInDirection: .left, withLayout: .tiles) ?? (nil, nil)
    let (dParent, dOwnIndex) = window.closestParent(hasChildrenInDirection: .down, withLayout: .tiles) ?? (nil, nil)
    let (uParent, uOwnIndex) = window.closestParent(hasChildrenInDirection: .up, withLayout: .tiles) ?? (nil, nil)
    let (rParent, rOwnIndex) = window.closestParent(hasChildrenInDirection: .right, withLayout: .tiles) ?? (nil, nil)
    let table: [(CGFloat, TilingContainer?, Int?, Int?)] = [
        (lastAppliedLayoutRect.minX - rect.minX, lParent, 0,                        lOwnIndex),               // Horizontal, to the left of the window
        (rect.maxY - lastAppliedLayoutRect.maxY, dParent, dOwnIndex.map { $0 + 1 }, dParent?.children.count), // Vertical, to the down of the window
        (lastAppliedLayoutRect.minY - rect.minY, uParent, 0,                        uOwnIndex),               // Vertical, to the up of the window
        (rect.maxX - lastAppliedLayoutRect.maxX, rParent, rOwnIndex.map { $0 + 1 }, rParent?.children.count), // Horizontal, to the right of the window
    ]
    for (diff, parent, startIndex, pastTheEndIndex) in table {
        if let parent, let startIndex, let pastTheEndIndex, pastTheEndIndex - startIndex > 0 && abs(diff) > slack {
            let siblingDiff = diff.div(pastTheEndIndex - startIndex).orDie()
            let orientation = parent.orientation

            window.parentsWithSelf.lazy
                .prefix(while: { $0 != parent })
                .filter {
                    let parent = $0.parent as? TilingContainer
                    return parent?.orientation == orientation && parent?.layout == .tiles
                }
                .forEach { $0.setWeight(orientation, $0.getWeightBeforeResize(orientation) + diff) }
            for sibling in parent.children[startIndex ..< pastTheEndIndex] {
                sibling.setWeight(orientation, sibling.getWeightBeforeResize(orientation) - siblingDiff)
            }
        }
    }
    currentlyManipulatedWithMouseWindowId = window.windowId
}

#if AEROSPACE_EMBEDDED
    @MainActor private var resizeWithMouseIsStarting = false

    /// The neighbours of a window that the mouse resizes follow it picture by picture, so the
    /// gap between them keeps its width.
    ///
    /// `resizeWithMouse` in a session cannot: it waits for the window's app to tell of each
    /// new size, then asks it for its focus and its frame, and an app in the middle of a
    /// resize answers late. The neighbours moved a dozen times a second, a good way behind,
    /// and the gap opened and closed with the mouse. Here every picture of the screen has its
    /// step, and the step goes by the pointer. The edge the mouse holds stays as far from the
    /// pointer as it was, so the pointer tells where that edge is going to be before the
    /// window's own app shows it there, and the neighbours are sent to where it will be by
    /// the time their apps show them (`WindowMotion.lead`).
    @MainActor
    enum MouseResizeFollow {
        private struct Grab {
            let windowId: UInt32
            /// Where the window was laid out before the mouse took it: left, top, right, bottom.
            let layout: [CGFloat]
            let layoutRect: Rect
            /// How far each of those edges is from the pointer. Nil for an edge the mouse
            /// does not hold.
            var offsets: [CGFloat?]
            /// The edges and the pointer when the window was taken.
            let firstEdges: [CGFloat]
            let firstPointer: CGPoint
            /// Whether an edge has been seen to go with the pointer: the mouse does resize.
            var confirmed = false
            /// Where the pointer was lately, newest last.
            var trail: [(at: CFTimeInterval, pointer: CGPoint)]
            /// The pointer's speed lately, in points a second.
            var speed: CGFloat = 0
            var movedAt: CFTimeInterval
            /// The edges as last seen, and the speed of the fastest of those the mouse holds.
            var edges: [CGFloat]
            var edgeSpeed: CGFloat = 0
            /// How long the window's own app takes to show an edge where the pointer is.
            var delay: CFTimeInterval = 0.012
            /// The frame the neighbours were last laid out by.
            var applied: [CGFloat]?
        }

        /// How near an edge the pointer is when the mouse holds it. More than the few points
        /// around the edge that take a click: the first step comes when the pointer has
        /// left already.
        private static let grip: CGFloat = 24
        /// The furthest ahead of now a pointer's place is guessed, by its speed.
        private static let longestGuess: CFTimeInterval = 0.02
        private static var grab: Grab?
        /// A window that turned out not to be resized, until the mouse button is up again.
        private static var refused: UInt32?
        private static var pacer: MotionPacer?
        private static var laying = false
        private static var layAgain = false

        /// Whether the mouse is seen to resize the window.
        static func isResizing(_ windowId: UInt32) -> Bool { grab?.windowId == windowId && grab?.confirmed == true }
        static var isFollowing: Bool { grab != nil }

        /// Whether the window is followed, from now or already: the mouse is resizing it.
        /// The pointer on one of its edges says so, whichever app is in front.
        static func takes(_ window: Window) -> Bool {
            if grab?.windowId == window.windowId { return true }
            guard isLeftMouseButtonDown else {
                refused = nil
                return false
            }
            guard grab == nil, refused != window.windowId, !window.isHiddenInCorner,
                  currentlyManipulatedWithMouseWindowId == nil || currentlyManipulatedWithMouseWindowId == window.windowId,
                  case .tilingContainer = window.windowParentCases,
                  let layout = window.lastAppliedLayoutPhysicalRect,
                  let shown = WindowMotion.frameOnScreen(of: window.windowId) else { return false }
            let pointer = mouseLocation
            let edges = [shown.minX, shown.minY, shown.maxX, shown.maxY]
            let along = [pointer.x, pointer.y, pointer.x, pointer.y]
            let across = [pointer.y, pointer.x, pointer.y, pointer.x]
            let from = [shown.minY, shown.minX, shown.minY, shown.minX]
            let upTo = [shown.maxY, shown.maxX, shown.maxY, shown.maxX]
            var offsets: [CGFloat?] = (0 ..< 4).map { index in
                let onEdge = abs(edges[index] - along[index]) <= grip && across[index] >= from[index] - grip && across[index] <= upTo[index] + grip
                return onEdge ? edges[index] - along[index] : nil
            }
            // Of two edges across from each other, in a narrow window, the nearer one.
            for (near, far) in [(0, 2), (1, 3)] {
                guard let a = offsets[near], let b = offsets[far] else { continue }
                offsets[abs(a) <= abs(b) ? far : near] = nil
            }
            guard offsets.contains(where: { $0 != nil }) else { return false }
            let now = CACurrentMediaTime()
            grab = Grab(
                windowId: window.windowId,
                layout: [layout.minX, layout.minY, layout.maxX, layout.maxY],
                layoutRect: layout,
                offsets: offsets,
                firstEdges: edges,
                firstPointer: pointer,
                trail: [(now, pointer)],
                movedAt: now,
                edges: edges,
            )
            pacer = WindowMotion.pacer { step() }
            step()
            return true
        }

        private static func stop() {
            pacer?.stop()
            pacer = nil
            grab = nil
        }

        private static func step() {
            guard var grab, isLeftMouseButtonDown, let window = Window.get(byId: grab.windowId),
                  case .tilingContainer = window.windowParentCases,
                  let shown = WindowMotion.frameOnScreen(of: grab.windowId) else { return stop() }
            let now = CACurrentMediaTime()
            let pointer = mouseLocation
            let last = grab.trail[grab.trail.count - 1]
            let moved = max(abs(pointer.x - last.pointer.x), abs(pointer.y - last.pointer.y))
            let elapsed = max(now - last.at, 0.001)
            grab.speed = max(moved / elapsed, grab.speed * 0.8)
            if moved >= 0.5 { grab.movedAt = now }
            grab.trail.append((now, pointer))
            if grab.trail.count > 24 { grab.trail.removeFirst() }
            let edges = [shown.minX, shown.minY, shown.maxX, shown.maxY]
            let along = [pointer.x, pointer.y, pointer.x, pointer.y]
            let firstAlong = [grab.firstPointer.x, grab.firstPointer.y, grab.firstPointer.x, grab.firstPointer.y]
            let edgeMoved = (0 ..< 4).map { grab.offsets[$0] == nil ? 0 : abs(edges[$0] - grab.edges[$0]) }.max() ?? 0
            grab.edgeSpeed = max(edgeMoved / elapsed, grab.edgeSpeed * 0.7)
            grab.edges = edges

            if !grab.confirmed {
                // The mouse resizes the window if an edge it seems to hold goes with it, and
                // the edge across from it stays: both go when the window is moved.
                let far = (0 ..< 4).map { grab.offsets[$0] == nil ? 0 : abs(along[$0] - firstAlong[$0]) }.max() ?? 0
                grab.confirmed = (0 ..< 4).contains { index in
                    guard grab.offsets[index] != nil else { return false }
                    let edge = edges[index] - grab.firstEdges[index], hand = along[index] - firstAlong[index]
                    let across = edges[(index + 2) % 4] - grab.firstEdges[(index + 2) % 4]
                    return abs(edge) >= 3 && edge * hand > 0 && abs(edge - hand) <= grip && abs(across) < abs(edge) / 2
                }
                if !grab.confirmed, far > 2 * grip {
                    // The pointer has gone and the edge has stayed: something else is dragged.
                    refused = grab.windowId
                    return stop()
                }
            }

            // The pointer rests and the window has come to it: this is how far its edges
            // are from the pointer, whatever they were taken to be.
            let rests = now - grab.movedAt > 0.08
            if rests {
                for index in 0 ..< 4 where grab.offsets[index] != nil { grab.offsets[index] = edges[index] - along[index] }
            }
            // How far behind the pointer the window's own app shows its edge, in time. Not
            // while the edge stands: an app takes a moment to start resizing.
            if grab.confirmed, !rests, grab.speed > 100, grab.edgeSpeed > 60 {
                for index in 0 ..< 4 {
                    guard let offset = grab.offsets[index] else { continue }
                    let hand = (along[index] - [last.pointer.x, last.pointer.y, last.pointer.x, last.pointer.y][index]) / elapsed
                    guard abs(hand) > 100 else { continue }
                    let behind = min(max((along[index] + offset - edges[index]) / hand, 0), 0.04)
                    grab.delay += (behind - grab.delay) * 0.1
                }
            }

            // The neighbours show a frame their lead after it is sent, the window its edge
            // `delay` after the pointer: they are sent to where the pointer is that much
            // later, or was that much earlier.
            let lead = window.nodeWorkspace?.rootTilingContainer.allLeafWindowsRecursive
                .filter { $0.windowId != grab.windowId }.map { WindowMotion.lead(of: $0.app.pid) }.max() ?? 0
            let then = guess(grab, at: now + lead - grab.delay)
            let alongThen = [then.x, then.y, then.x, then.y]
            // An edge goes where the pointer takes it, but no further from where it shows
            // than its own speed accounts for: the neighbours wait for a window that has not
            // set off yet, or that is at its smallest and stays behind.
            let reach = grab.edgeSpeed * 0.04 + 2
            var to = grab.layout
            for index in 0 ..< 4 {
                guard let offset = grab.offsets[index] else { continue }
                let ahead = grab.confirmed ? min(max(alongThen[index] + offset - edges[index], -reach), reach) : 0
                to[index] = (edges[index] + ahead).rounded()
            }
            if let applied = grab.applied, applied == to {
                self.grab = grab
                return
            }
            grab.applied = to
            self.grab = grab
            let rect = Rect(topLeftX: to[0], topLeftY: to[1], width: to[2] - to[0], height: to[3] - to[1])
            applyMouseResize(window, rect, since: grab.layoutRect, slack: 0.75)
            lay()
        }

        /// Where the pointer was at `time`, or will be going on as it does, a little way.
        private static func guess(_ grab: Grab, at time: CFTimeInterval) -> CGPoint {
            let trail = grab.trail
            let newest = trail[trail.count - 1]
            guard trail.count > 1 else { return newest.pointer }
            if time >= newest.at {
                let before = trail[trail.count - 2]
                let part = min(time - newest.at, longestGuess) / max(newest.at - before.at, 0.001)
                return CGPoint(
                    x: newest.pointer.x + (newest.pointer.x - before.pointer.x) * part,
                    y: newest.pointer.y + (newest.pointer.y - before.pointer.y) * part,
                )
            }
            guard let index = trail.lastIndex(where: { $0.at <= time }) else { return trail[0].pointer }
            let a = trail[index], b = trail[index + 1]
            let part = (time - a.at) / max(b.at - a.at, 0.001)
            return CGPoint(x: a.pointer.x + (b.pointer.x - a.pointer.x) * part, y: a.pointer.y + (b.pointer.y - a.pointer.y) * part)
        }

        /// One layout pass, and one more after it for whatever came meanwhile.
        private static func lay() {
            if laying {
                layAgain = true
                return
            }
            laying = true
            Task.startUnstructured { @MainActor in
                defer { laying = false }
                repeat {
                    layAgain = false
                    try await layoutWorkspacesNow()
                } while layAgain
            }
        }
    }
#endif

extension TreeNode {
    @MainActor
    fileprivate func getWeightBeforeResize(_ orientation: Orientation) -> CGFloat {
        let currentWeight = getWeight(orientation) // Check assertions
        return getUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
            ?? (lastAppliedLayoutVirtualRect?.getDimension(orientation) ?? currentWeight)
            .also { putUserData(key: adaptiveWeightBeforeResizeWithMouseKey, data: $0) }
    }

    fileprivate func resetResizeWeightBeforeResizeRecursive() {
        cleanUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
        for child in children {
            child.resetResizeWeightBeforeResizeRecursive()
        }
    }
}
