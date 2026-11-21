#if AEROSPACE_EMBEDDED
    import AppKit

    /// Where the windows of an accordion go, as pleats. The focused window lies in front, and
    /// every other window keeps a pleat on its side of it: the windows before the focused one
    /// show their leading edges in the room before it, the windows after it their trailing
    /// edges in the room after it, each pleat a share of that side's room. So every window
    /// shows, and going one window on slides the next one out of its pleat while the one it
    /// leaves folds into the other side.
    ///
    /// Each side that has windows gets the same room, which grows with the number of windows
    /// (`room`). A side with none has no room: the focused window takes it, so the first or
    /// last window leaves no desktop bare. Away from the ends the focused window never moves
    /// or changes size.
    ///
    /// A pleat shows only if the windows on its side are stacked in order, each in front of
    /// the ones farther from the focused window (`raises`).
    enum AccordionPleats {
        struct Span: Equatable {
            /// From the start of the accordion, along its orientation.
            var offset: CGFloat
            var length: CGFloat
        }

        /// The room on each side of the focused window for `count` windows: as much as makes
        /// every pleat `pleat` wide with the focused window in the middle, so one pleat's room
        /// for two or three windows, and more for every window after, up to `most`
        /// (`accordion-padding` and `accordion-max-padding`). Past `most` the pleats share it.
        static func room(count: Int, pleat: CGFloat, most: CGFloat) -> CGFloat {
            let wanted = pleat * max(1, CGFloat(count - 1) / 2)
            return max(0, min(most, wanted)).rounded()
        }

        /// The span of each of `count` windows along `length`, the window at `focus` in front.
        static func spans(count: Int, focus: Int, length: CGFloat, room wanted: CGFloat) -> [Span] {
            guard count > 1 else { return [Span(offset: 0, length: length)] }
            let room = max(0, min(wanted, (length / 4).rounded(.down)))
            let before = focus, after = count - 1 - focus
            let roomBefore = before > 0 ? room : 0, roomAfter = after > 0 ? room : 0
            // The windows behind keep one size wherever the focus goes, so only the window that
            // comes to or leaves an end changes size. With two windows nothing changes at all.
            let behind = count == 2 ? length - room : length - 2 * room
            return (0 ..< count).map { index in
                if index < focus {
                    return Span(offset: (room * CGFloat(index) / CGFloat(before)).rounded(), length: behind)
                } else if index > focus {
                    let end = length - room * CGFloat(count - 1 - index) / CGFloat(after)
                    return Span(offset: (end - behind).rounded(), length: behind)
                } else {
                    return Span(offset: roomBefore, length: length - roomBefore - roomAfter)
                }
            }
        }

        /// The windows to raise, in turn, for every pleat to show: on each side the windows
        /// nearer the focused one must lie in front of the farther ones. `children` holds the
        /// window ids of each child of the accordion, `frontToBack` the order the screen has
        /// them in now. Windows not on screen are left out.
        ///
        /// Stepping one window at a time keeps the order: the focused window was in front and
        /// becomes the nearest on its side. A jump (a click on a far pleat, ⌘-Tab) does not:
        /// the windows passed over are raised from the farthest in, and the focused one last,
        /// back in front of them. Empty when all is in order.
        static func raises(children: [[UInt32]], focus: Int, frontToBack: [UInt32]) -> [UInt32] {
            guard children.indices.contains(focus) else { return [] }
            var rank: [UInt32: Int] = [:]
            for (index, id) in frontToBack.enumerated() where rank[id] == nil { rank[id] = index }
            var result: [UInt32] = []
            // Each side, nearest the focused window first.
            for side in [Array(children[..<focus].reversed()), Array(children[(focus + 1)...])] where side.count > 1 {
                // The farthest window in front of one nearer: it and every one nearer go up.
                var farthest: Int?
                for nearer in 0 ..< side.count - 1 {
                    guard let nearerBack = side[nearer].compactMap({ rank[$0] }).max(),
                          let fartherFront = side[nearer + 1].compactMap({ rank[$0] }).min() else { continue }
                    if nearerBack > fartherFront { farthest = nearer + 1 }
                }
                if let farthest { result += side[...farthest].reversed().flatMap(\.self) }
            }
            if !result.isEmpty { result += children[focus] }
            return result
        }
    }

    /// Keeps the windows of each accordion on screen stacked so that every pleat shows
    /// (`AccordionPleats.raises`). Looked at when an accordion's windows or its focus change.
    /// A window raised this way does not take the focus: it goes behind the front window of
    /// the app in front.
    @MainActor
    enum AccordionStack {
        /// The windows and focus each accordion was last looked at for.
        private static var lookedAt: [ObjectIdentifier: [UInt32]] = [:]
        /// The raises under way: the next ones wait for them.
        private static var underWay: Task<Void, Never>?

        static func keepInOrder(_ container: TilingContainer, focus: Int) {
            let children: [[UInt32]] = container.children.enumerated().map { index, child -> [UInt32] in
                var ids = child.allLeafWindowsRecursive.map(\.windowId)
                // In a container in front, its most recent window goes up last, so it ends in front.
                if index == focus, let recent = child.mostRecentWindowRecursive?.windowId, let at = ids.firstIndex(of: recent) {
                    ids.append(ids.remove(at: at))
                }
                return ids
            }
            let key = ObjectIdentifier(container)
            let signature: [UInt32] = children.flatMap { $0 + [0] } + [UInt32(focus)]
            if lookedAt[key] == signature { return }
            if lookedAt.count > 64 { lookedAt = [:] }
            lookedAt[key] = signature
            // With at most one window on each side there is no order to keep.
            guard focus >= 2 || children.count - 1 - focus >= 2 else { return }
            guard children.joined().allSatisfy({ MacWindow.allWindowsMap[$0] != nil }) else { return }
            let before = underWay
            underWay = Task { @MainActor in
                await before?.value
                let raises = AccordionPleats.raises(children: children, focus: focus, frontToBack: windowsFrontToBack())
                guard let front = raises.last, let frontWindow = MacWindow.allWindowsMap[front] else { return }
                if WindowMotion.logging { WindowMotion.log("accordion: raising \(raises.count) window(s) to keep the pleats in order") }
                for id in raises {
                    guard let window = MacWindow.allWindowsMap[id] else { continue }
                    try? await window.macApp.raise(id)
                    // A window of the front window's app goes in front of it. That goes back in
                    // front at once, so the next window raised lands behind it as the others do.
                    if id != front, window.macApp.pid == frontWindow.macApp.pid { try? await frontWindow.macApp.raise(front) }
                }
            }
        }

        /// The window numbers on screen, the front one first.
        private static func windowsFrontToBack() -> [UInt32] {
            let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
            return windows.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        }
    }
#endif
