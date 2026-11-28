import AppKit
import Common

#if AEROSPACE_EMBEDDED
    // Most apps keep their windows from getting smaller than some size: a terminal with its
    // tabs, Finder with its sidebar. A tile smaller than that leaves the window as large as its
    // app lets it be, lying over the windows beside it. So the layout gives such a window a tile
    // it fits in, and takes the difference from the tiles beside it.
    //
    // No app says how small its windows can be. It is seen: a window at rest where the layout
    // put it, and larger than the layout made it, cannot be smaller (`LeastSizes`). A new
    // window is found out sooner, on its way to its tile (`KeptSize`), so the others make room
    // for it once. The weights of the tiles are left as they are, so a window that is let
    // smaller one day, or gets more room, has the share it was meant to have.

    extension Window {
        /// Whether what the window is seen to do changes what is known of its least size.
        /// `shown` is the size it has, at rest, after it was last set to `asked`.
        @discardableResult
        func noteSize(shown: CGSize, asked: CGSize) -> Bool {
            let before = leastSize
            leastSize.width = Self.leastLength(known: leastSize.width, shown: shown.width, asked: asked.width)
            leastSize.height = Self.leastLength(known: leastSize.height, shown: shown.height, asked: asked.height)
            return leastSize != before
        }

        private static func leastLength(known: CGFloat, shown: CGFloat, asked: CGFloat) -> CGFloat {
            // Longer than asked: it would not go shorter.
            if shown > asked + 1 { return shown }
            // Shorter than it was taken to be able to: its app lets it now, how short is not known.
            if shown < known - 1 { return 0 }
            return known
        }
    }

    /// The size a window on its way keeps while step after step asks it for less. Its app says
    /// what size the window has right after each step (`MotionStep.asksBack`), so a window that
    /// will not go smaller is found out while it travels, not once everything is at rest.
    struct KeptSize {
        /// How long a window has to keep one length, asked for less all the while, to be taken
        /// not to go shorter: two steps in a row. An app sets the size it is asked for before
        /// it answers (so did all fourteen tried on 15 Nov 2026: AppKit, Electron, Java, two
        /// browsers), and one that only did so a step late would have another length each
        /// time. Any longer and the window is further on its way to the wrong place: after
        /// 40 ms it had gone 25 points, and came back.
        static let patience: CFTimeInterval = 0.012

        private var width = Length()
        private var height = Length()

        /// What the window, which has the size `has` right after a step asked it for `asked`,
        /// has kept for long enough, each way. Zero where it does as asked, and where it has
        /// not kept its length for that long yet.
        mutating func kept(asked: CGSize, has: CGSize, at now: CFTimeInterval) -> CGSize {
            CGSize(
                width: width.kept(asked: asked.width, has: has.width, at: now),
                height: height.kept(asked: asked.height, has: has.height, at: now),
            )
        }

        private struct Length {
            var length: CGFloat = 0
            var since: CFTimeInterval = 0

            mutating func kept(asked: CGFloat, has: CGFloat, at now: CFTimeInterval) -> CGFloat {
                guard has > asked + 1 else {
                    length = 0
                    return 0
                }
                guard abs(has - length) <= 1 else {
                    length = has
                    since = now
                    return 0
                }
                return now - since >= KeptSize.patience ? has : 0
            }
        }
    }

    extension Window {
        /// The window keeps the size `kept` on its way (`KeptSize`, zero where it does as
        /// asked): it cannot be smaller. Whether that changes what is known of it.
        @discardableResult
        func noteKept(_ kept: CGSize) -> Bool {
            let before = leastSize
            if kept.width > 0, abs(kept.width - leastSize.width) > 1 { leastSize.width = kept.width }
            if kept.height > 0, abs(kept.height - leastSize.height) > 1 { leastSize.height = kept.height }
            return leastSize != before
        }
    }

    extension Rect {
        /// Where a window sent to this frame comes to rest when it does not go under `least`:
        /// its top left corner as asked, and as large as it stays.
        func grown(to least: CGSize) -> Rect {
            Rect(topLeftX: topLeftX, topLeftY: topLeftY, width: max(width, least.width), height: max(height, least.height))
        }
    }

    extension TreeNode {
        /// The least length of the node's tile along `axis` for every window in it to fit, the
        /// gaps between them counted. Zero where nothing is known of its windows.
        @MainActor
        func leastLength(along axis: Orientation, gaps: ResolvedGaps) -> CGFloat {
            switch nodeCases {
                case .window(let window):
                    return window.isFullscreen ? 0 : axis == .h ? window.leastSize.width : window.leastSize.height
                case .tilingContainer(let container):
                    let lengths = container.children.map { $0.leastLength(along: axis, gaps: gaps) }
                    // One behind the other (an accordion), or side by side across `axis`: the longest.
                    guard container.layout == .tiles, container.orientation == axis else { return lengths.max() ?? 0 }
                    guard lengths.contains(where: { $0 > 0 }) else { return 0 }
                    let gap = CGFloat(gaps.inner.get(axis))
                    return lengths.reduce(0, +) + gap * CGFloat(max(lengths.count - 1, 0))
                default:
                    return 0
            }
        }
    }

    extension TilingContainer {
        /// The least length of each child's tile along the container's orientation, its share
        /// of the gaps counted as the layout counts it. Zero where nothing is known.
        @MainActor
        func leastTileLengths(gaps: ResolvedGaps) -> [CGFloat] {
            let rawGap = CGFloat(gaps.inner.get(orientation))
            let lastIndex = children.indices.last
            return children.enumerated().map { i, child in
                let length = child.leastLength(along: orientation, gaps: gaps)
                return length > 0 ? length + rawGap - (i == 0 ? rawGap / 2 : 0) - (i == lastIndex ? rawGap / 2 : 0) : 0
            }
        }

        /// Makes `node`'s tile `diff` longer, the others giving it up evenly, as `resize` does,
        /// but from the tiles as they are on screen and with none going under its least. The
        /// weights become the tiles as shown: a press that cannot move a window leaves nothing
        /// behind, so the next press the other way moves it at once. Where the windows cannot
        /// all fit anyway, it resizes as before.
        @MainActor
        func resizeKeepingLeastSizes(_ node: TreeNode, by diff: CGFloat, gaps: ResolvedGaps) -> Bool {
            guard let index = children.firstIndex(of: node), children.count > 1 else { return false }
            let least = leastTileLengths(gaps: gaps)
            let weights = children.map { $0.getWeight(orientation) }
            guard least.contains(where: { $0 > 0 }), least.reduce(0, +) <= weights.reduce(0, +) else { return false }
            var sizes = fittedSizes(weights, least: least)
            if diff < 0 {
                // Shorter, down to its least: the others share what it gives up.
                let given = min(-diff, max(sizes[index] - least[index], 0))
                for i in sizes.indices { sizes[i] += i == index ? -given : given / CGFloat(children.count - 1) }
            } else {
                // Longer: the others give it up evenly, each down to its least, those with room
                // left giving up what those without could not.
                var wanted = diff
                while wanted > 0.5 {
                    let giving = sizes.indices.filter { $0 != index && sizes[$0] - least[$0] > 0.5 }
                    if giving.isEmpty { break }
                    let share = wanted / CGFloat(giving.count)
                    for i in giving {
                        let given = min(share, sizes[i] - least[i])
                        sizes[i] -= given
                        sizes[index] += given
                        wanted -= given
                    }
                }
            }
            for (child, size) in zip(children, sizes) { child.setWeight(orientation, size) }
            return true
        }
    }

    /// The tiles' lengths with room for each one's `least`: a tile wished shorter than that
    /// gets it, and the others give it up by their shares, none going under its own. `wished`
    /// as they are where all have room, and where there is not room for all.
    func fittedSizes(_ wished: [CGFloat], least: [CGFloat]) -> [CGFloat] {
        let total = wished.reduce(0, +)
        guard zip(wished, least).contains(where: { $0 < $1 }), least.reduce(0, +) <= total else { return wished }
        var sizes = wished
        var kept: Set<Int> = []
        while true {
            let short = sizes.indices.filter { !kept.contains($0) && sizes[$0] < least[$0] }
            if short.isEmpty { return sizes }
            kept.formUnion(short)
            let others = sizes.indices.filter { !kept.contains($0) }
            let room = total - kept.reduce(0) { $0 + least[$1] }
            let shares = others.reduce(0) { $0 + wished[$1] }
            for index in kept { sizes[index] = least[index] }
            for index in others { sizes[index] = shares > 0 ? wished[index] * room / shares : room / CGFloat(others.count) }
        }
    }

    /// Finds the windows that cannot be as small as their tiles, by what the screen shows.
    ///
    /// After every layout pass, once the windows have come to rest, each tiled window on screen
    /// is looked at: one that is where the layout put it and larger than the layout made it is
    /// set once more, since a frame can get lost on its way to a busy app, and if it is still as
    /// large after that, it cannot be smaller. The windows are then laid out again, with room
    /// for it.
    @MainActor
    enum LeastSizes {
        /// How long the windows are left alone before they are looked at: an app shows a frame
        /// it was sent within a few pictures of the screen.
        private static let rest: CFTimeInterval = 0.15
        private static var check: Task<(), Never>?
        /// The windows seen larger than asked and set once more: the size seen, and when.
        private static var doubted: [UInt32: (size: CGSize, at: CFTimeInterval)] = [:]

        /// A layout pass is done: looks at the windows once they are at rest.
        static func checkSoon() {
            guard check == nil else { return }
            check = Task.startUnstructured { @MainActor in
                repeat {
                    try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000))
                } while WindowMotion.isUnderWay || CACurrentMediaTime() - WindowMotion.lastSentAt < rest
                check = nil
                // The mouse resizes or moves a window: the next pass looks again.
                if isLeftMouseButtonDown { return }
                let found = look()
                if found.doubts { checkSoon() }
                if found.learned, TrayMenuModel.shared.isEnabled { scheduleCancellableCompleteRefreshSession(.ax("leastSize")) }
            }
        }

        private static func look() -> (learned: Bool, doubts: Bool) {
            let windows = MacWindow.allWindows.filter { window in
                window.parent is TilingContainer && !window.isHiddenInCorner && !window.isFullscreen
                    && window.windowId != currentlyManipulatedWithMouseWindowId
            }
            let shown = WindowMotion.framesOnScreen(of: windows.map(\.windowId))
            let now = CACurrentMediaTime()
            var learned = false
            var doubts = false
            var stillDoubted: [UInt32: (size: CGSize, at: CFTimeInterval)] = [:]
            for window in windows {
                let id = window.windowId
                // Somewhere else than the layout put it: something else moved it, and its size
                // says nothing.
                guard let asked = WindowMotion.restingPlace(of: id), let frame = shown[id],
                      abs(frame.topLeftX - asked.topLeftX) <= 1, abs(frame.topLeftY - asked.topLeftY) <= 1 else { continue }
                let size = frame.size
                let least = window.leastSize
                // Larger than asked, by more than is known of it already.
                let larger = size.width > asked.width + 1 && abs(size.width - least.width) > 1
                    || size.height > asked.height + 1 && abs(size.height - least.height) > 1
                if larger {
                    guard let doubt = doubted[id], abs(doubt.size.width - size.width) <= 1, abs(doubt.size.height - size.height) <= 1 else {
                        stillDoubted[id] = (size, now)
                        window.macApp.setAxFrame(id, asked.topLeftCorner, asked.size)
                        doubts = true
                        continue
                    }
                    if now - doubt.at < rest {
                        stillDoubted[id] = doubt
                        doubts = true
                        continue
                    }
                }
                if window.noteSize(shown: size, asked: asked.size) {
                    learned = true
                    if WindowMotion.logging {
                        let least = window.leastSize
                        WindowMotion.log("window \(id): at rest \(Int(size.width))x\(Int(size.height)), asked for \(Int(asked.width))x\(Int(asked.height)): cannot be smaller than \(Int(least.width))x\(Int(least.height))")
                    }
                }
            }
            doubted = stillDoubted
            return (learned, doubts)
        }
    }
#endif
