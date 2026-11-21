#if AEROSPACE_EMBEDDED
    import AppKit

    /// Where the windows of an accordion go, as pleats. Every window is the same size and lies
    /// one pleat on from the window before it, so the first reaches the start of the accordion
    /// and the last its end. The focused window lies in front: the windows before it show
    /// their leading edges before it, the windows after it their trailing edges after it. So
    /// every window shows, and a side with one window behind is one pleat wide.
    ///
    /// No window moves or changes size when the focus goes to another one: only which lies in
    /// front changes. They move when a window comes or goes, as the pleats then take more or
    /// less room (`room`).
    ///
    /// A pleat shows only if the windows on its side are stacked in order, each in front of
    /// the ones farther from the focused window (`raises`).
    enum AccordionPleats {
        struct Span: Equatable {
            /// From the start of the accordion, along its orientation.
            var offset: CGFloat
            var length: CGFloat
        }

        /// The room the pleats of `count` windows take in all: `pleat` for each window but one,
        /// up to `most` (`accordion-padding` and `accordion-max-padding`). Past `most` the
        /// pleats share it.
        static func room(count: Int, pleat: CGFloat, most: CGFloat) -> CGFloat {
            max(0, min(most, pleat * CGFloat(count - 1))).rounded()
        }

        /// The span of each of `count` windows along `length`, their pleats taking `room`.
        static func spans(count: Int, length: CGFloat, room wanted: CGFloat) -> [Span] {
            guard count > 1 else { return [Span(offset: 0, length: length)] }
            let room = max(0, min(wanted, (length / 4).rounded(.down)))
            return (0 ..< count).map { index in
                Span(offset: (room * CGFloat(index) / CGFloat(count - 1)).rounded(), length: length - room)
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
        /// back in front of them. The farthest window with a nearer one behind it stays where
        /// it is: with the nearer ones up it lies behind them. So every window in the list is
        /// behind one it goes over, and its raise shows on screen (`liesInFront`). Empty when
        /// all is in order.
        static func raises(children: [[UInt32]], focus: Int, frontToBack: [UInt32]) -> [UInt32] {
            guard children.indices.contains(focus) else { return [] }
            var rank: [UInt32: Int] = [:]
            for (index, id) in frontToBack.enumerated() where rank[id] == nil { rank[id] = index }
            var result: [UInt32] = []
            // Each side, nearest the focused window first.
            for side in [Array(children[..<focus].reversed()), Array(children[(focus + 1)...])] where side.count > 1 {
                // The farthest window in front of one nearer: every one nearer goes up.
                var farthest: Int?
                for nearer in 0 ..< side.count - 1 {
                    guard let nearerBack = side[nearer].compactMap({ rank[$0] }).max(),
                          let fartherFront = side[nearer + 1].compactMap({ rank[$0] }).min() else { continue }
                    if nearerBack > fartherFront { farthest = nearer + 1 }
                }
                if let farthest { result += side[..<farthest].reversed().flatMap(\.self) }
            }
            if !result.isEmpty { result += children[focus] }
            return result
        }
    }

    extension AccordionPleats {
        /// Whether the screen has a window of the child at `focus` in front of every other
        /// window of the accordion. `frontToBack` as in `raises`. True with none of them on
        /// screen.
        static func focusedIsInFront(children: [[UInt32]], focus: Int, frontToBack: [UInt32]) -> Bool {
            guard children.indices.contains(focus) else { return true }
            let all = Set(children.joined())
            guard let front = frontToBack.first(where: all.contains) else { return true }
            return children[focus].contains(front)
        }

        /// The windows the window `id` goes over when raised: the ones farther from the focused
        /// window on its side, and for a window of the child at `focus` all the others.
        static func farther(than id: UInt32, children: [[UInt32]], focus: Int) -> [UInt32] {
            guard let index = children.firstIndex(where: { $0.contains(id) }) else { return [] }
            if index == focus { return children.enumerated().filter { $0.offset != focus }.flatMap(\.element) }
            return (index < focus ? children[..<index] : children[(index + 1)...]).flatMap(\.self)
        }

        /// Whether the screen has the window `id` in front of each of `others`. Windows not on
        /// screen are left out.
        static func liesInFront(_ id: UInt32, of others: [UInt32], frontToBack: [UInt32]) -> Bool {
            guard let rank = frontToBack.firstIndex(of: id) else { return true }
            return others.allSatisfy { other in frontToBack.firstIndex(of: other).map { rank < $0 } ?? true }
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
                // A focus the engine asked for lands a moment after the layout. A window raised
                // before it lands goes behind the window the focus leaves, which then stays in
                // front of the nearer ones on its side. So the raises wait for the focused
                // window to come in front, and make way for a later look at the same accordion.
                var order = windowsFrontToBack()
                let patience = ContinuousClock.now + .milliseconds(400)
                while !AccordionPleats.focusedIsInFront(children: children, focus: focus, frontToBack: order), ContinuousClock.now < patience {
                    try? await Task.sleep(for: .milliseconds(20))
                    guard lookedAt[key] == signature else { return }
                    order = windowsFrontToBack()
                }
                // A second time for a window whose raise did not show in time.
                for _ in 0 ..< 2 {
                    let raises = AccordionPleats.raises(children: children, focus: focus, frontToBack: order)
                    guard let front = raises.last, let frontWindow = MacWindow.allWindowsMap[front] else { return }
                    if WindowMotion.logging { WindowMotion.log("accordion: raising \(raises.count) window(s) to keep the pleats in order") }
                    for id in raises {
                        guard lookedAt[key] == signature else { return }
                        guard let window = MacWindow.allWindowsMap[id] else { continue }
                        try? await window.macApp.raise(id)
                        // A window of the front window's app goes in front of it. That goes back in
                        // front at once, so the next window raised lands behind it as the others do.
                        if id != front, window.macApp.pid == frontWindow.macApp.pid { try? await frontWindow.macApp.raise(front) }
                        // Some apps bring the window up a moment after they answer. The next one
                        // goes up once this one shows, or this one would land in front of it.
                        let under = AccordionPleats.farther(than: id, children: children, focus: focus)
                        let patience = ContinuousClock.now + .milliseconds(250)
                        while !AccordionPleats.liesInFront(id, of: under, frontToBack: windowsFrontToBack()), ContinuousClock.now < patience {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                    }
                    order = windowsFrontToBack()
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
