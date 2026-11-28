#if AEROSPACE_EMBEDDED
    import Foundation

    /// The height the windows put away in a monitor's corner are parked at, one for all.
    ///
    /// A parked window is asked to the monitor's bottom edge, all but a sliver of it off screen.
    /// Its app keeps its title bar on screen though, and a window with more than a title bar up
    /// there (Reeder, Spotify, Chrome) ends higher than the rest. In front of the rest it covers
    /// their slivers whole: macOS counts every window under it as hidden and their apps stop
    /// drawing them. The moment it leaves the corner, as its workspace comes on screen, they
    /// all show again at once: ten apps drew their windows anew in the same instant and the
    /// window server stood still for 200 to 400 ms, in the middle of Space Cube's turn to that
    /// workspace (28 Nov).
    ///
    /// Windows parked at one height never hide one another, whatever their order: each one's
    /// rounded corner lets the one under it show. Tried in the corner: a window in front hides
    /// those parked 25 points or more below its top, and none nearer. So every window is parked
    /// as high as the highest any app holds its own, and one coming or going changes nothing
    /// for the rest.
    enum ParkingHeight {
        /// The height the windows of a monitor were parked at last, and the bottom it was for.
        struct Line: Equatable {
            let bottom: CGFloat
            let top: CGFloat
        }

        /// How far above the bottom an app may hold a parked window. One found farther up is
        /// not parked there, and the rest do not follow it.
        static let reach: CGFloat = 200

        /// An app may put its window a point off where it was asked. Taken for a window held
        /// higher, every pass would take the rest up after it.
        static let slack: CGFloat = 2

        /// The most of a parked window's width that shows on its monitor.
        static let sliver: CGFloat = 2

        /// Each monitor's height from the pass before, by the monitor's top left corner.
        @MainActor private static var lines: [CGPoint: Line] = [:]

        /// The top every window parked on a monitor gets: `bottom`, where a window is asked to
        /// with nothing known (the monitor's bottom edge less a point), or the height they were
        /// parked at `last`, or higher still, the top of a window its app holds above that
        /// (`tops`: those of the windows parked there now).
        static func top(bottom: CGFloat, last: Line?, parked tops: [CGFloat]) -> CGFloat {
            let line = last.flatMap { $0.bottom == bottom ? $0.top : nil } ?? bottom
            return tops.filter { $0 < line - slack && $0 >= bottom - reach }.min() ?? line
        }

        /// Whether a window at `frame` is parked on the monitor showing `visible`: no more than
        /// a sliver of its width is there, in either bottom corner.
        static func isParked(_ frame: Rect, on visible: Rect) -> Bool {
            let showing = min(frame.maxX, visible.maxX) - max(frame.minX, visible.minX)
            return showing > 0 && showing <= sliver
        }

        /// The top to park at on each monitor (by its top left corner) in this layout pass,
        /// from where the window server has the windows of `workspaces`, those off screen, now.
        /// One question for all of them, answered in under a millisecond.
        @MainActor
        static func tops(for workspaces: [Workspace]) -> [CGPoint: CGFloat] {
            let windows = workspaces.flatMap { workspace in
                workspace.allLeafWindowsRecursive.map { (monitor: workspace.workspaceMonitor, id: $0.windowId) }
            }
            let frames = WindowMotion.framesOnScreen(of: windows.map(\.id))
            var visible: [CGPoint: Rect] = [:]
            var parked: [CGPoint: [CGFloat]] = [:]
            for window in windows {
                let key = window.monitor.rect.topLeftCorner
                visible[key] = window.monitor.visibleRect
                if let frame = frames[window.id], isParked(frame, on: window.monitor.visibleRect) {
                    parked[key, default: []].append(frame.minY)
                }
            }
            var tops: [CGPoint: CGFloat] = [:]
            for (key, rect) in visible {
                let bottom = rect.maxY - 1
                let top = top(bottom: bottom, last: lines[key], parked: parked[key] ?? [])
                lines[key] = Line(bottom: bottom, top: top)
                tops[key] = top
            }
            return tops
        }
    }
#endif
