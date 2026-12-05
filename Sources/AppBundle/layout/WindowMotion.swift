#if AEROSPACE_EMBEDDED
    import AppKit
    import Common

    /// Moves windows to their laid-out frames in eased steps rather than at once, so a layout
    /// change (a layout or resize key, a window opening or closing, one floating or tiling
    /// again) shows the windows travelling to their new places instead of jumping there.
    ///
    /// A layout pass holds its frames (`begin`, `hold`, `finish`). At the end of the pass the
    /// windows sent to the same frame as last time are set at once, as before (most passes
    /// change nothing: every refresh lays out again). The others start a motion from where
    /// they are, in steps on the main actor that keep time with the screen (`MotionPacer`), each
    /// setting the windows' frames through the accessibility API. The apps draw every step themselves, as they do
    /// when a window is resized by hand, so nothing is pictured and nothing can mismatch.
    ///
    /// Each window follows its place through a row of lags (`Motion.stages`): it gathers speed
    /// and slows into its place, but never goes slower than a point for every picture of the
    /// screen (`leastSpeed`). A window sent somewhere else while it travels (the resize key
    /// pressed again) carries on from where it is, at the speed it has, with no stop in
    /// between.
    ///
    /// Two windows side by side belong to two apps, and each takes its own time to show a
    /// step. So that the gap between them keeps its width, every frame has its edges on whole
    /// points, and each app is sent where its windows will be by the time it shows them: how
    /// long that takes is read off the window server at every step (`measureLeads`).
    ///
    /// The windows making room for one that opens, and filling in after one that closes, go
    /// another way (`Shape.room`): quick off the mark and slowing all the way, as a spring
    /// without bounce does. It is the way the panes of a terminal slide when one is split or
    /// closed, at a slower pace.
    ///
    /// A window that opens goes first, and the others wait where they are until it all but
    /// covers its place (`Wait`). Setting off together, they are out of its place before it
    /// has grown into it, and the desktop shows there meanwhile (filmed on 15 Nov 2026: for
    /// about 150 ms of a motion of 280).
    ///
    /// A new window may not go as small as its tile (a password manager that is 784 points
    /// wide at the least, in a third of the screen). Its app says so at every step (`has`), and
    /// the windows are laid out again with room for it at once, while the others still wait:
    /// they make room once. Found only when all are at rest (`LeastSizes`), they made room
    /// twice, for the tile it was meant to have and then for the one it fits in.
    ///
    /// Not every change moves: nothing moves while a mouse button is down (the windows follow
    /// the pointer), at startup, from a window's parking place in a corner (the host turns a
    /// cube for that) or when a small new window arrives or has just gone again (popups some
    /// apps open as windows: making room for each of them would read as flicker).
    @MainActor
    enum WindowMotion {
        /// How long the lags of a motion of some fifty points take to come to rest: the same
        /// for a layout or resize key and for the windows making room for one that comes or
        /// filling in after one that goes. The window is there sooner, since it does not creep
        /// over its last points (`leastSpeed`): at 0.3, a resize of fifty points is done 0.2 s
        /// after it sets off and a change of layout 0.35 s after.
        /// Read each time, so `defaults write dev.kenfos.space-cube.engine motionDuration -float 0.2`
        /// changes it live, no restart needed.
        static var duration: CFTimeInterval {
            let set = UserDefaults.standard.double(forKey: "motionDuration")
            return set > 0 ? set : 0.3
        }
        /// The response of the spring the windows make room and fill in on, in seconds. At 0.5
        /// a window is half way after 135 ms and within a hundredth of its way after 530 ms.
        /// Rex's panes, whose spring this is, were filmed at 0.2 (half way after 55 ms, there
        /// after 210 ms), which is quick for whole windows.
        /// `defaults write dev.kenfos.space-cube.engine roomResponse -float 0.3` sets another.
        static var roomResponse: CFTimeInterval {
            let set = UserDefaults.standard.double(forKey: "roomResponse")
            return set > 0 ? set : 0.5
        }
        /// How long after a window opened or closed a pass is one of windows making room.
        private static let roomTime: CFTimeInterval = 0.5
        /// How near its place each edge of a new window has to be for the others to set off,
        /// in points. They take a moment to gather speed, in which it closes the rest.
        private static let nearlyThere: CGFloat = 20
        /// DEBUG: `defaults write dev.kenfos.space-cube.engine motionLog -bool true` logs each pass
        /// and each step to the engine's log.
        static let logging = UserDefaults.standard.bool(forKey: "motionLog")
        /// Steps per second, at most: one for each picture the fastest screen shows. An app
        /// that takes longer over a step skips to the next.
        private static var frameInterval: CFTimeInterval {
            1.0 / Double(min(max(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60, 60), 120))
        }
        /// How many lags a window follows its place through. More of them gather speed more
        /// gently, fewer more suddenly.
        private static let lagCount = 5
        /// The least speed of a window on its way, in points a second: a point for every
        /// picture of the screen, so every picture has its step. A step on its own, with
        /// pictures before and after it that have none, finds its app at rest, and an app at
        /// rest shows the place of a step one picture before its size: the edge that should
        /// stay where it is flickers a point out and back. So a window neither creeps into
        /// its place nor out of the one it leaves.
        private static var leastSpeed: Double { 1 / frameInterval }
        /// Lags of `duration / settling` each are within half a point of the end of a
        /// fifty-point way after `duration`.
        private static let settling: Double = 11.6
        /// The longest an app's steps are sent ahead (`leads`).
        private static let longestLead: CFTimeInterval = 0.08
        /// How many of the frames sent to a window are kept to tell its picture's age by.
        private static let trailLength = 32
        /// How long after the screen has shown a picture the step for the next one is sent. A
        /// step sent just as the screen shows a picture has its place in that one and its size
        /// in the next, which shows as a flicker of the edge that should stay where it is.
        fileprivate static let stepPhase: CFTimeInterval = 0.003
        /// A new window smaller than this part of the screen is a popup or a panel.
        private static let smallWindowShare: CGFloat = 1.0 / 12
        /// A small new window gone again this soon after it arrived was a popup.
        private static let popupLifetime: CFTimeInterval = 3

        private struct Held: Sendable {
            let windowId: UInt32
            let target: Rect
            let isNew: Bool
        }

        /// The way a window takes to its place: through how many lags, of how long each.
        private struct Shape {
            let lagCount: Int
            let lag: CFTimeInterval

            /// For a layout or resize key: gathers speed gently, slows gently.
            @MainActor static var keys: Shape { Shape(lagCount: WindowMotion.lagCount, lag: duration / settling) }
            /// For windows making room or filling in: two lags in a row are a spring without
            /// bounce, of `roomResponse`.
            @MainActor static var room: Shape { Shape(lagCount: 2, lag: roomResponse / (2 * .pi)) }
        }

        /// The windows that make room for new ones, kept where they are until those are nearly
        /// in their places. Their frames stay in `pendingTargets` meanwhile.
        private struct Wait {
            /// The new windows on their way.
            var comers: Set<UInt32>
            var items: [Held]
            let shape: Shape
        }

        private struct Motion {
            let window: MacWindow
            /// The frame (x, y, width, height) through each lag in turn: the first follows
            /// `to`, each next one the one before, and the last is the way the window keeps to.
            var stages: [SIMD4<Double>]
            /// Where the window is: as far on as the last lag has gone, or further, since it
            /// never goes slower than `leastSpeed`.
            var place: SIMD4<Double>
            var to: Rect
            /// The time `stages` and `place` are of. Later than now before the window sets off.
            var at: CFTimeInterval
            /// How long each lag takes to close most of its distance.
            var lag: CFTimeInterval
            /// The least speed towards `to`, in points a second.
            var leastSpeed: Double
            /// Whether the window changes place, and size, on this way: one that does not is
            /// spared that half of every step.
            var movesOrigin: Bool
            var movesSize: Bool
            /// A new window, on its way to its first place.
            let comes: Bool
            /// The frame of the last step.
            var sent: Rect
            /// The frames sent, newest last, each with the time of its tick: the one that shows
            /// on screen tells how old the picture of this window is (`age`).
            var trail: [(at: CFTimeInterval, frame: Rect)] = []
            var steps = 0

            init(window: MacWindow, from: Rect, to: Rect, at: CFTimeInterval, shape: Shape, leastSpeed: Double, comes: Bool) {
                self.window = window
                self.comes = comes
                stages = Array(repeating: from.numbers, count: shape.lagCount)
                place = from.numbers
                self.to = to
                self.at = at
                self.lag = shape.lag
                self.leastSpeed = leastSpeed
                movesOrigin = !from.hasOrigin(of: to)
                movesSize = !from.hasSize(of: to)
                sent = from
            }

            /// Somewhere else to go, from where the window is and at the speed it has. It keeps
            /// the lags it has, and takes as long over them as the new way would over its own.
            mutating func retarget(_ target: Rect, shape: Shape) {
                movesOrigin = movesOrigin || !to.hasOrigin(of: target)
                movesSize = movesSize || !to.hasSize(of: target)
                to = target
                lag = shape.lag * Double(shape.lagCount) / Double(stages.count)
            }

            mutating func advance(to now: CFTimeInterval) {
                guard now > at else { return }
                self = advanced(by: now - at)
                at = now
            }

            /// Where the motion is `time` later, in steps of a millisecond or less, so the
            /// way does not depend on how often it is asked.
            func advanced(by time: CFTimeInterval) -> Motion {
                guard time > 0 else { return self }
                var later = self
                let count = Int((time / 0.001).rounded(.up))
                let each = time / Double(count)
                let part = 1 - exp(-each / max(lag, 0.0001))
                let target = to.numbers
                let last = later.stages.count - 1
                for _ in 0 ..< count {
                    let before = later.stages[last]
                    var ahead = target
                    for index in later.stages.indices {
                        later.stages[index] += (ahead - later.stages[index]) * part
                        ahead = later.stages[index]
                    }
                    later.place = Motion.next(after: later.place, step: later.stages[last] - before, towards: target, least: leastSpeed * each)
                }
                return later
            }

            /// The place after `place`: the step of the last lag further on, and no less than
            /// `least` points nearer `target`. A step away from `target` (the window was sent
            /// somewhere else while it travelled) is taken as it is: the window turns round
            /// with the lags.
            private static func next(after place: SIMD4<Double>, step: SIMD4<Double>, towards target: SIMD4<Double>, least: Double) -> SIMD4<Double> {
                let rest = target - place
                let far = max(abs(rest[0]), abs(rest[1]), abs(rest[2]), abs(rest[3]))
                guard far > 0 else { return target }
                // The part of the rest of the way that the step covers.
                let share = (step * rest).sum() / (rest * rest).sum()
                guard share >= 0 else { return place + step }
                let taken = max(share, least / far)
                return taken >= 1 ? target : place + rest * taken
            }

            /// Whether the window's app is asked what size it has after the next step
            /// (`WindowMotion.has`): a new window that still has to get smaller, which it may
            /// not do. One that only grows is spared the question.
            var asksBack: Bool {
                comes && (to.width < place[2] - 1 || to.height < place[3] - 1)
            }

            /// Within half a point of the place.
            var hasArrived: Bool {
                let target = to.numbers
                return (0 ..< 4).allSatisfy { abs(place[$0] - target[$0]) < 0.5 }
            }

            /// Where the window is, with every edge on a whole point.
            var frame: Rect {
                Rect(topLeftX: place[0], topLeftY: place[1], width: place[2], height: place[3]).onWholePoints
            }

            /// How long ago the frame the screen shows was sent. Nil when it is none of the
            /// last ones, and near the end of the way, where a frame that stays only gets older.
            func age(of shown: Rect, at now: CFTimeInterval) -> CFTimeInterval? {
                guard let newest = trail.last, now - newest.at < 0.03 else { return nil }
                return trail.last { $0.frame.isClose(to: shown) }.map { now - $0.at }
            }
        }

        /// One step of the windows of one app.
        private struct AppStep {
            let app: MacApp
            var steps: [MotionStep] = []
            var changed = false
            /// Where each window's middle is after the step, and how far all of them go in it.
            private var middles: [CGPoint] = []
            private var travel = CGPoint.zero

            init(app: MacApp) { self.app = app }

            mutating func add(_ step: MotionStep, from: Rect, to: Rect, changed: Bool) {
                steps.append(step)
                middles.append(to.center)
                travel = travel + (to.center - from.center)
                if changed { self.changed = true }
            }

            /// The steps with the window that comes last on the way first, when the windows
            /// travel one way. An app is given its windows one after the other and shows them
            /// a picture or three apart. Two side by side that both go left: with the right
            /// one set first they lie over each other for that moment, which is not seen, and
            /// with the left one first the desktop shows between them (filmed with three Finder
            /// windows on 15 Nov 2026: a strip 75 to 134 points wide in 6 of 20 pictures).
            /// Nil for a window on its own, and when they go no way in common.
            var trailingFirst: [MotionStep]? {
                guard steps.count > 1 else { return nil }
                let across = abs(travel.x) >= abs(travel.y)
                let way = across ? travel.x : travel.y
                guard abs(way) >= 1 else { return nil }
                let along = middles.map { across ? $0.x : $0.y }
                return zip(steps, along).sorted { way > 0 ? $0.1 < $1.1 : $0.1 > $1.1 }.map(\.0)
            }
        }

        private static var collecting = false
        private static var held: [Held] = []
        /// The windows of this pass that were parked in a corner and come on screen (`returns`).
        private static var returning: Set<UInt32> = []
        /// Where each window was last sent: the same frame again is set at once.
        private static var lastTargets: [UInt32: Rect] = [:]
        /// Where each window is on its way to, while its frame is still being read.
        private static var pendingTargets: [UInt32: Rect] = [:]
        private static var motions: [UInt32: Motion] = [:]
        private static var pacer: MotionPacer?
        /// How old each app's windows are on screen, on average: the time from the tick a
        /// frame is sent at to the screen showing it, and half the time until the next one
        /// shows. Its steps are sent this far ahead, so the windows of a slow app and of a
        /// fast one show the same moment of the motion and the gap between them keeps its
        /// width.
        private static var leads: [pid_t: CFTimeInterval] = [:]
        /// How long each app's calls take, from the tick to the frame set: its lead until the
        /// first of its frames has been seen on screen.
        private static var callTimes: [pid_t: CFTimeInterval] = [:]
        /// When each small new window (a popup, a panel) arrived, for a few seconds: the layout
        /// snapping back once it is gone again is as instant as its arrival was.
        private static var smallArrivals: [UInt32: CFTimeInterval] = [:]
        /// Until when the passes are of windows making room: one opened or closed just now.
        private static var roomUntil: CFTimeInterval = 0
        private static var waiting: Wait?
        /// What each new window on its way keeps for a size while it is asked for less.
        private static var kept: [UInt32: KeptSize] = [:]
        /// When a new window was found not to go as small as its tile, until the pass that
        /// lays the windows out with room for it has come: the others wait for that pass too.
        private static var roomAskedAt: CFTimeInterval?
        /// The longest they wait for it.
        private static let layoutPatience: CFTimeInterval = 0.25
        private static var passBeganAt: CFTimeInterval = 0
        private static var laying = false
        private static var layAgain = false
        /// When a window was last sent somewhere it was not: its app shows it there a moment later.
        private(set) static var lastSentAt: CFTimeInterval = 0

        /// Whether any window is on its way, or about to set off.
        static var isUnderWay: Bool { collecting || !motions.isEmpty || !pendingTargets.isEmpty || waiting != nil }

        /// Where the layout last put the window, if it is not on its way anywhere else.
        static func restingPlace(of id: UInt32) -> Rect? {
            motions[id] == nil && pendingTargets[id] == nil ? lastTargets[id] : nil
        }

        static func begin() {
            collecting = true
            held = []
            returning = []
            passBeganAt = CACurrentMediaTime()
        }

        /// The window was parked in a corner and comes on screen in this pass: it is set at
        /// once, wherever the layout puts it (see `finish`).
        static func returns(_ windowId: UInt32) {
            if collecting { returning.insert(windowId) }
        }

        /// Keeps the frame for the end of the pass. False when no pass is collecting: set it now.
        static func hold(_ window: MacWindow, _ topLeft: CGPoint, _ size: CGSize) -> Bool {
            guard collecting else { return false }
            // On whole points: an app rounds half a point its own way, and two apps side by
            // side differently, which makes the gap between them a point wider or narrower.
            let target = Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height).onWholePoints
            held.append(Held(windowId: window.windowId, target: target, isNew: lastTargets[window.windowId] == nil))
            return true
        }

        /// Sets the frames that are no change at once, and starts the rest on their way.
        static func finish() {
            collecting = false
            defer { LeastSizes.checkSoon() }
            // The pass that has room for the new window that would not go as small as its tile.
            if let asked = roomAskedAt, passBeganAt >= asked { roomAskedAt = nil }
            let batch = held
            held = []
            let now = CACurrentMediaTime()
            smallArrivals = smallArrivals.filter { now - $0.value < popupLifetime }
            var changed: [Held] = []
            let returned = returning
            returning = []
            for item in batch {
                let id = item.windowId
                if returned.contains(id), motions[id] == nil {
                    // Back from a corner, with nowhere on screen to travel from: set now, before
                    // the windows it takes the place of are parked (`layoutWorkspaces`). Sent by
                    // `start`, as a window whose place the engine did not know yet (the first
                    // time after it starts, or a layout changed while it was parked), it came
                    // after them, and the wallpaper showed in between (183 ms, filmed).
                    set(item)
                    continue
                }
                if let motion = motions[id], motion.to.isClose(to: item.target) { continue }  // on its way there
                if let pending = pendingTargets[id], pending.isClose(to: item.target) { continue }
                if motions[id] == nil, let last = lastTargets[id], last.isClose(to: item.target) {
                    // Back where it is: it no longer waits to go anywhere else (`Wait`).
                    pendingTargets.removeValue(forKey: id)
                    MacWindow.allWindowsMap[id]?.macApp.setAxFrame(id, item.target.topLeftCorner, item.target.size)
                    continue
                }
                changed.append(item)
            }
            guard !changed.isEmpty else { return }

            // The layout snapping back once a small window that just appeared is gone again.
            let popupGone = smallArrivals.keys.contains { MacWindow.allWindowsMap[$0] == nil }
            if popupGone { smallArrivals = smallArrivals.filter { MacWindow.allWindowsMap[$0.key] != nil } }

            if isLeftMouseButtonDown || isStartup || popupGone {
                if logging {
                    let why = isLeftMouseButtonDown ? "the mouse is down" : isStartup ? "startup" : "a popup went"
                    log("pass: \(changed.count) new frame(s) set at once, \(why)")
                }
                // The neighbours of a window the mouse resizes follow it in steps, the place
                // before the size like every step (`MacApp.setAxFramesStep`), one job for each
                // app. Set the other way round, the far edge of each flickers.
                var steps: [pid_t: (app: MacApp, steps: [MotionStep])] = [:]
                for item in changed {
                    let id = item.windowId
                    guard isLeftMouseButtonDown, let window = MacWindow.allWindowsMap[id], let last = lastTargets[id],
                          last.showsOn((window.nodeMonitor ?? mainMonitor).rect),
                          !motions.values.contains(where: { $0.window.macApp.pid == window.macApp.pid && $0.window.windowId != id })
                    else {
                        set(item)
                        continue
                    }
                    motions.removeValue(forKey: id)
                    pendingTargets.removeValue(forKey: id)
                    lastTargets[id] = item.target
                    let step = MotionStep(windowId: id, topLeft: item.target.topLeftCorner, size: item.target.size, number: 0)
                    steps[window.macApp.pid, default: (window.macApp, [])].steps.append(step)
                }
                for (_, group) in steps { group.app.setAxFramesStep(group.steps, log: logging) }
                if !steps.isEmpty { lastSentAt = now }
                return
            }
            // A new window makes this a pass of windows making room, as one that closed did.
            if changed.contains(where: \.isNew) { roomUntil = now + roomTime }
            let shape: Shape = now < roomUntil ? .room : .keys
            // A window on its way goes on from where it is: no stop, and nothing to read.
            let travelling = changed.filter { motions[$0.windowId] != nil }
            for item in travelling {
                motions[item.windowId]?.retarget(item.target, shape: shape)
                pendingTargets.removeValue(forKey: item.windowId)
                lastTargets[item.windowId] = item.target
            }
            let resting = changed.filter { motions[$0.windowId] == nil }
            if logging, !travelling.isEmpty { log("pass: \(travelling.count) on their way sent somewhere else") }
            guard !resting.isEmpty else { return }
            for item in resting { pendingTargets[item.windowId] = item.target }
            // Where the windows are now is read on their apps' threads: not under the layout
            // pass, which a later refresh may cancel.
            Task.startUnstructured { @MainActor in
                await start(resting, with: travelling, shape: shape)
            }
        }

        /// Starts the motions of `items`, from where their windows are now. `travelling` are
        /// the windows of the same pass that were on their way already. `afterComers`: these
        /// are the windows that waited for new ones, which are in their places now.
        private static func start(_ items: [Held], with travelling: [Held], shape: Shape, afterComers: Bool = false) async {
            // A window the screen shows where it was last put is at rest there: nothing to ask
            // its app, which may be slow to answer just now (it is opening or closing a window).
            let shown = framesOnScreen(of: items.map(\.windowId))
            var frames: [UInt32: Rect] = [:]
            for item in items {
                if let last = lastTargets[item.windowId], let frame = shown[item.windowId], frame.isClose(to: last) {
                    frames[item.windowId] = last
                }
            }
            // The others are asked, all the apps at once: each read waits on its app's thread.
            let asked = items.filter { frames[$0.windowId] == nil }
            let reads = asked.map { item in
                let id = item.windowId
                return Task { @MainActor () -> Rect? in
                    guard let window = MacWindow.allWindowsMap[id] else { return nil }
                    return try? await window.getAxRect(.cancellable)
                }
            }
            for (item, read) in zip(asked, reads) {
                if let frame = await read.value { frames[item.windowId] = frame }
            }
            // A pass that came meanwhile may have sent a window somewhere else, or it is gone.
            let current = items.filter { item in
                pendingTargets[item.windowId].map { $0.isClose(to: item.target) } ?? false && MacWindow.allWindowsMap[item.windowId] != nil
            }
            for item in current { pendingTargets.removeValue(forKey: item.windowId) }

            // A small new window: a popup or a panel. The pass moves at once, it and the room
            // the others make for it.
            let popup = current.first { item in
                guard item.isNew, let from = frames[item.windowId], let window = MacWindow.allWindowsMap[item.windowId] else { return false }
                let visible = (window.nodeMonitor ?? mainMonitor).visibleRect
                return from.width * from.height < visible.width * visible.height * smallWindowShare
            }
            if let popup {
                let now = CACurrentMediaTime()
                for item in current where item.isNew { smallArrivals[item.windowId] = now }
                if logging {
                    let from = frames[popup.windowId]
                    log("pass: \(current.count) set at once, a small new window (\(Int(from?.width ?? 0))x\(Int(from?.height ?? 0)))")
                }
                for item in current { set(item) }
                for item in travelling where motions[item.windowId]?.to.isClose(to: item.target) == true { set(item) }
                return
            }

            // The windows set off together, late by the longest lead among their apps: the
            // step that sets a slow app's window off is sent that much ahead of time, and one
            // sent any later would show after a fast app's window has left.
            let leads = current.compactMap { MacWindow.allWindowsMap[$0.windowId]?.macApp.pid }.map { lead(of: $0) }
            let now = CACurrentMediaTime() + (leads.max() ?? 0)
            var movers: [(item: Held, window: MacWindow, from: Rect)] = []
            for item in current {
                let id = item.windowId
                guard let window = MacWindow.allWindowsMap[id] else { continue }
                let monitor = (window.nodeMonitor ?? mainMonitor).rect
                guard let from = frames[id], !from.isClose(to: item.target), from.showsOn(monitor) else {
                    // Already there, or not on this screen now: parked in a corner, on another
                    // monitor, or unknown.
                    set(item)
                    continue
                }
                movers.append((item, window, from))
            }
            // New windows first. The others wait until those are nearly in their places, and so
            // do the ones a later pass sends off while a new window is still on its way.
            var comers = Set(movers.filter(\.item.isNew).map(\.item.windowId))
            if let waiting { comers.formUnion(waiting.comers.filter { motions[$0] != nil }) }
            let othersWait = !afterComers && !comers.isEmpty
            var moving = 0
            var kept: [Held] = []
            for mover in movers {
                let id = mover.item.windowId
                if othersWait, !mover.item.isNew {
                    pendingTargets[id] = mover.item.target
                    kept.append(mover.item)
                    continue
                }
                motions[id] = Motion(
                    window: mover.window, from: mover.from, to: mover.item.target, at: now, shape: shape, leastSpeed: leastSpeed,
                    comes: mover.item.isNew,
                )
                lastTargets[id] = mover.item.target
                moving += 1
            }
            if othersWait {
                let ids = Set(kept.map(\.windowId))
                let all = (waiting?.items.filter { !ids.contains($0.windowId) } ?? []) + kept
                waiting = all.isEmpty ? nil : Wait(comers: comers, items: all, shape: shape)
            }
            if logging {
                let wait = kept.isEmpty ? "" : ", \(kept.count) wait for the new one"
                log("pass: \(moving) of \(current.count) on their way, \(shape.lagCount) lags of \(Int(shape.lag * 1000)) ms\(wait)")
            }
            if moving > 0, pacer == nil {
                pacer = MotionPacer(interval: frameInterval, phase: stepPhase) { tick() }
            }
        }

        private static func tick() {
            let now = CACurrentMediaTime()
            let shown = measureLeads(at: now)
            // One job per app and step: an app's windows share one thread, and each on its own
            // would leave the others' steps waiting until they are dropped.
            var steps: [pid_t: AppStep] = [:]
            for (id, var motion) in motions {
                motion.advance(to: now)
                let app = motion.window.macApp
                if motion.hasArrived {
                    // The last step, whole, in the same job as the app's other windows.
                    motions.removeValue(forKey: id)
                    let last = MotionStep(
                        windowId: id, topLeft: motion.to.topLeftCorner, size: motion.to.size, number: motion.steps + 1, asksBack: motion.asksBack,
                    )
                    steps[app.pid, default: AppStep(app: app)].add(last, from: motion.sent, to: motion.to, changed: true)
                    if logging { log("window \(id): arrived after \(motion.steps) steps") }
                    continue
                }
                let frame = motion.advanced(by: now + lead(of: app.pid) - motion.at).frame
                let changed = !frame.isClose(to: motion.sent)
                let step = MotionStep(
                    windowId: id,
                    topLeft: motion.movesOrigin ? frame.topLeftCorner : nil,
                    size: motion.movesSize ? frame.size : nil,
                    number: motion.steps + 1,
                    asksBack: motion.asksBack,
                )
                // A window with nothing new still goes with the others of its app: the job
                // takes the place of the one before, which may not have been done yet.
                steps[app.pid, default: AppStep(app: app)].add(step, from: motion.sent, to: frame, changed: changed)
                if changed {
                    motion.steps += 1
                    motion.sent = frame
                    motion.trail.append((now, frame))
                    if motion.trail.count > trailLength { motion.trail.removeFirst() }
                }
                motions[id] = motion
            }
            for (_, group) in steps where group.changed {
                lastSentAt = now
                let ordered = group.trailingFirst
                group.app.setAxFramesStep(ordered ?? group.steps, inOrder: ordered != nil, log: logging)
            }
            letTheOthersGo(shown)
            // Windows that still wait are set off from here, so the steps go on for them.
            if motions.isEmpty, waiting == nil {
                pacer?.stop()
                pacer = nil
            }
        }

        /// Sets the windows that waited for new ones off, once the screen shows each of those
        /// nearly in its place, or it is there, or no longer on its way.
        private static func letTheOthersGo(_ shown: [UInt32: Rect]) {
            guard let wait = waiting else { return }
            // The new window will not go as small as its tile: the others set off once the
            // windows are laid out with room for it, to where they stay.
            if let asked = roomAskedAt, CACurrentMediaTime() - asked < layoutPatience { return }
            let there = wait.comers.allSatisfy { id in
                guard let motion = motions[id] else { return true }
                // One that will not go as small as its tile comes to rest larger than it.
                return (shown[id] ?? motion.sent).isWithin(nearlyThere, of: motion.to.grown(to: motion.window.leastSize))
            }
            guard there else { return }
            waiting = nil
            if logging { log("the new window is nearly there: \(wait.items.count) set off after it") }
            Task.startUnstructured { @MainActor in
                await start(wait.items, with: [], shape: wait.shape, afterComers: true)
            }
        }

        /// How far ahead the steps of the app are sent: how long it takes to show a frame.
        static func lead(of pid: pid_t) -> CFTimeInterval {
            leads[pid] ?? min((callTimes[pid] ?? 0) + frameInterval, longestLead)
        }

        /// Takes each app's lead from the window server: of the frames sent to a window, the
        /// one the screen shows now tells how old its picture is. The time an app's calls take
        /// says little about it: a slow app answers at once and draws the frame two or three
        /// pictures later. Returns where the screen shows each window on its way.
        @discardableResult
        private static func measureLeads(at now: CFTimeInterval) -> [UInt32: Rect] {
            let shown = framesOnScreen(of: Array(motions.keys))
            var ages: [pid_t: (sum: CFTimeInterval, count: Double)] = [:]
            for (id, motion) in motions {
                guard let frame = shown[id], let age = motion.age(of: frame, at: now) else { continue }
                let pid = motion.window.macApp.pid
                ages[pid] = ((ages[pid]?.sum ?? 0) + age, (ages[pid]?.count ?? 0) + 1)
            }
            for (pid, found) in ages {
                let age = min(found.sum / found.count, longestLead)
                leads[pid] = leads[pid].map { $0 + (age - $0) * 0.1 } ?? age
            }
            return shown
        }

        /// A pacer in time with the screen, as the motions have.
        static func pacer(_ step: @escaping @MainActor () -> Void) -> MotionPacer {
            MotionPacer(interval: frameInterval, phase: stepPhase, step: step)
        }

        /// Where the window server has the window now.
        static func frameOnScreen(of id: UInt32) -> Rect? {
            framesOnScreen(of: [id])[id]
        }

        /// Where the window server has each window now: what the screen shows.
        static func framesOnScreen(of ids: [UInt32]) -> [UInt32: Rect] {
            // The list is asked for by window numbers in place of pointers.
            var pointers: [UnsafeRawPointer?] = unsafe ids.map { unsafe UnsafeRawPointer(bitPattern: UInt($0)) }
            guard let array = unsafe CFArrayCreate(kCFAllocatorDefault, &pointers, pointers.count, nil),
                  let windows = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return [:] }
            var frames: [UInt32: Rect] = [:]
            for window in windows {
                guard let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
                frames[id] = Rect(topLeftX: rect.minX, topLeftY: rect.minY, width: rect.width, height: rect.height)
            }
            return frames
        }

        /// An app has done a step, `took` after the tick that sent it.
        static func stepDone(_ pid: pid_t, took: CFTimeInterval) {
            let took = min(took, longestLead)
            callTimes[pid] = callTimes[pid].map { $0 + (took - $0) * 0.2 } ?? took
        }

        /// A new window on its way has the size `has` right after a step asked it for `asked`.
        /// One that keeps a size while it is asked for less will not go smaller (`KeptSize`):
        /// the windows are laid out again with room for it, now, while the others wait for it.
        static func has(_ windowId: UInt32, asked: CGSize, has: CGSize) {
            guard let motion = motions[windowId], motion.comes else {
                kept.removeValue(forKey: windowId)
                return
            }
            let keeps = kept[windowId, default: KeptSize()].kept(asked: asked, has: has, at: CACurrentMediaTime())
            guard motion.window.noteKept(keeps) else { return }
            if logging {
                log("window \(windowId): keeps \(Int(has.width))x\(Int(has.height)), asked for \(Int(asked.width))x\(Int(asked.height)): laid out again")
            }
            layOutAgain()
        }

        /// One layout pass now, and one more after it for whatever came meanwhile. A refresh
        /// would bring a pass too, but only once the windows rest: every step of a motion makes
        /// its app tell that the window moved, which starts the refresh under way anew (a pass
        /// asked for that way came 655 ms later, filmed on 15 Nov 2026).
        private static func layOutAgain() {
            guard TrayMenuModel.shared.isEnabled else { return }
            roomAskedAt = CACurrentMediaTime()
            if laying {
                layAgain = true
                return
            }
            laying = true
            Task.startUnstructured { @MainActor in
                defer { laying = false }
                repeat {
                    layAgain = false
                    try? await layoutWorkspacesNow()
                } while layAgain
            }
        }

        /// A direct frame set (parking the window, a mouse move): whatever motion it had ends.
        static func cancel(_ windowId: UInt32) {
            motions.removeValue(forKey: windowId)
            pendingTargets.removeValue(forKey: windowId)
            kept.removeValue(forKey: windowId)
        }

        /// The window is gone: the others fill in.
        static func forget(_ windowId: UInt32) {
            cancel(windowId)
            // The next passes are of windows filling in.
            if lastTargets.removeValue(forKey: windowId) != nil { roomUntil = CACurrentMediaTime() + roomTime }
            // A new window gone before the others made room for it: they stay where they are.
            if var wait = waiting, wait.comers.remove(windowId) != nil {
                if wait.comers.isEmpty {
                    for item in wait.items where pendingTargets[item.windowId]?.isClose(to: item.target) == true {
                        pendingTargets.removeValue(forKey: item.windowId)
                    }
                    waiting = nil
                } else {
                    waiting = wait
                }
            }
        }

        /// The engine is stopping: the windows are put back at once.
        static func cancelAll() {
            motions = [:]
            pendingTargets = [:]
            kept = [:]
            roomAskedAt = nil
            waiting = nil
            pacer?.stop()
            pacer = nil
        }

        private static func set(_ item: Held) {
            let id = item.windowId
            motions.removeValue(forKey: id)
            pendingTargets.removeValue(forKey: id)
            lastTargets[id] = item.target
            lastSentAt = CACurrentMediaTime()
            MacWindow.allWindowsMap[id]?.macApp.setAxFrame(id, item.target.topLeftCorner, item.target.size)
        }

        /// A line in the engine's log, with the time in seconds since the Mac started.
        static func log(_ message: String) {
            FileHandle.standardError.write(Data("motion: \(String(format: "%.3f", CACurrentMediaTime())) \(message)\n".utf8))
        }
    }

    /// Calls `step` once for every picture the screen shows, `phase` after the one before: the
    /// screen's own clock where there is one (macOS 14 and later), a timer otherwise and should
    /// that clock ever stop.
    @MainActor
    final class MotionPacer: NSObject {
        private let interval: CFTimeInterval
        private let phase: CFTimeInterval
        private let step: @MainActor () -> Void
        private var link: AnyObject?
        private var timer: Timer?
        private var lastStep: CFTimeInterval = 0
        private var stopped = false

        init(interval: CFTimeInterval, phase: CFTimeInterval, step: @escaping @MainActor () -> Void) {
            self.interval = interval
            self.phase = phase
            self.step = step
            super.init()
            if #available(macOS 14.0, *), let screen = NSScreen.screens.max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }) {
                let link = screen.displayLink(target: self, selector: #selector(refreshed(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.timerFired() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stop() {
            stopped = true
            if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
            link = nil
            timer?.invalidate()
            timer = nil
        }

        @available(macOS 14.0, *)
        @objc private func refreshed(_ link: CADisplayLink) {
            let wait = link.timestamp + phase - CACurrentMediaTime()
            guard wait > 0.0005 else { return fire() }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated { self?.fire() }
            }
        }

        private func timerFired() {
            if link == nil || CACurrentMediaTime() - lastStep > 2.5 * interval { fire() }
        }

        private func fire() {
            guard !stopped else { return }
            lastStep = CACurrentMediaTime()
            step()
        }
    }

    /// Where a window goes when it leaves the tiles to float: the middle of its screen, with
    /// room above and below so a window floated from a full-height tile touches neither the
    /// menu bar nor the Dock. AeroSpace itself leaves a floating window where it was.
    enum FloatingPlacement {
        /// The room kept free above and below, as a share of the visible height.
        static let verticalPadding: CGFloat = 0.06

        /// `size`, shortened when it would reach into the padding.
        static func size(_ size: CGSize, in visible: Rect) -> CGSize {
            let padding = (visible.height * verticalPadding).rounded()
            return CGSize(width: size.width, height: min(size.height, visible.height - 2 * padding))
        }

        /// The top-left corner that centers a window of `size`. A window too large for the
        /// area keeps to its top or left edge, so its title bar stays reachable.
        static func topLeft(of size: CGSize, in visible: Rect) -> CGPoint {
            CGPoint(
                x: visible.topLeftX + max(((visible.width - size.width) / 2).rounded(), 0),
                y: visible.topLeftY + max(((visible.height - size.height) / 2).rounded(), 0),
            )
        }
    }

    extension Rect {
        fileprivate func isClose(to other: Rect) -> Bool {
            abs(topLeftX - other.topLeftX) < 1 && abs(topLeftY - other.topLeftY) < 1
                && abs(width - other.width) < 1 && abs(height - other.height) < 1
        }

        /// Whether each edge is within `points` of the same edge of `other`.
        fileprivate func isWithin(_ points: CGFloat, of other: Rect) -> Bool {
            abs(minX - other.minX) <= points && abs(minY - other.minY) <= points
                && abs(maxX - other.maxX) <= points && abs(maxY - other.maxY) <= points
        }

        /// Whether more than a sliver of the frame is on `monitor`. AeroSpace parks the windows
        /// of other workspaces with a point of each on screen.
        fileprivate func showsOn(_ monitor: Rect) -> Bool {
            let visibleWidth = min(maxX, monitor.maxX) - max(minX, monitor.minX)
            let visibleHeight = min(maxY, monitor.maxY) - max(minY, monitor.minY)
            return visibleWidth >= 8 && visibleHeight >= 8
        }

        fileprivate var numbers: SIMD4<Double> { SIMD4(topLeftX, topLeftY, width, height) }

        /// The frame with each edge on the nearest whole point. Rounding the place and the
        /// size instead would let an edge that stays where it is, the far edge of a window
        /// whose near edge moves, flicker between two points.
        fileprivate var onWholePoints: Rect {
            let left = topLeftX.rounded(), top = topLeftY.rounded()
            return Rect(topLeftX: left, topLeftY: top, width: (topLeftX + width).rounded() - left, height: (topLeftY + height).rounded() - top)
        }

        fileprivate func hasOrigin(of other: Rect) -> Bool {
            abs(topLeftX - other.topLeftX) < 0.5 && abs(topLeftY - other.topLeftY) < 0.5
        }

        fileprivate func hasSize(of other: Rect) -> Bool {
            abs(width - other.width) < 0.5 && abs(height - other.height) < 0.5
        }
    }
#endif
