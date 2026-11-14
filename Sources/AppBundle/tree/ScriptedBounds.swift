#if AEROSPACE_EMBEDDED
    import AppKit
    import Common

    /// Sets a window's place and size in one step, by asking its app the way a script does
    /// (`set bounds of window id 12 to {5, 44, 898, 1163}`).
    ///
    /// The accessibility API sets a window's place and its size in two calls, and an app shows
    /// the first a picture or two of the screen before the second. The edge of the window that
    /// should stay where it is (the right edge of a window whose left edge moves) stands a step
    /// out or in for that moment, and no order or timing of the two calls prevents it: filmed
    /// on Finder and on Chrome, the far edge was out of place in 15 to 35 of every 100 pictures
    /// of a glide. An app that takes its windows' bounds by Apple event sets both itself, at
    /// once: 0 pictures out of place, on both.
    ///
    /// Only an app that says it can be scripted is asked (`NSAppleScriptEnabled` or a scripting
    /// definition in its Info.plist): the Finder, browsers, terminals. An Electron app cannot be.
    /// macOS asks the user once for each such app whether Space Cube may control it. Until that
    /// is answered, and when the answer is no, the window is set the usual way.
    ///
    /// One for each app, used on that app's own thread: the events wait for their answers.
    /// `defaults write dev.kenfos.space-cube.engine scriptedBounds -bool false` switches it off.
    final class ScriptedBounds: @unchecked Sendable {
        private enum Access { case notAsked, asking, granted, refused }

        /// How long an app has to answer an event.
        private static let patience: TimeInterval = 0.25
        /// After this many requests in a row that an app did not carry out, it is left alone.
        private static let mostFailures = 3

        private let pid: pid_t
        private let canBeScripted: Bool
        private let lock = NSLock()
        /// Whether the user lets Space Cube control the app. Under `lock`: the question is put
        /// from another thread.
        private var access = Access.notAsked
        /// What the app calls each window: most often the window server's number for it.
        private var names: [UInt32: NSAppleEventDescriptor] = [:]
        /// Windows the app does not list among its own.
        private var unknown: Set<UInt32> = []
        private var failures = 0

        init(_ nsApp: NSRunningApplication) {
            pid = nsApp.processIdentifier
            let info = nsApp.bundleURL.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist")) }
            let enabled = info?["NSAppleScriptEnabled"]
            let saysSo = (enabled as? Bool) ?? ["yes", "true", "1"].contains((enabled as? String)?.lowercased() ?? "")
            canBeScripted = saysSo || info?["OSAScriptingDefinition"] != nil
        }

        private static var isOn: Bool {
            UserDefaults.standard.object(forKey: "scriptedBounds") == nil || UserDefaults.standard.bool(forKey: "scriptedBounds")
        }

        /// Sets the window's frame. False when the app cannot be asked or did not do it: the
        /// place and the size are then set the usual way. `current` is where the window is now.
        func set(_ windowId: UInt32, to frame: CGRect, from current: () -> CGRect?) -> Bool {
            guard canBeScripted, failures < Self.mostFailures, !unknown.contains(windowId), Self.isOn, isAllowed() else { return false }
            guard let name = names[windowId] ?? find(windowId, at: current()) else {
                unknown.insert(windowId)
                return false
            }
            names[windowId] = name
            let event = event("setd", property("pbnd", of: window(name)))
            let edges = NSAppleEventDescriptor.list()
            for (index, edge) in [frame.minX, frame.minY, frame.maxX, frame.maxY].enumerated() {
                edges.insert(NSAppleEventDescriptor(int32: Int32(edge.rounded())), at: index + 1)
            }
            event.setParam(edges, forKeyword: code("data"))
            guard send(event) != nil else {
                // The app may know the window by another name by now.
                names.removeValue(forKey: windowId)
                failures += 1
                return false
            }
            failures = 0
            return true
        }

        /// Whether the user lets Space Cube control the app. The first time this puts the
        /// question, which macOS may pass on to the user, and says no until it is answered.
        private func isAllowed() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            switch access {
                case .granted: return true
                case .asking, .refused: return false
                case .notAsked:
                    access = .asking
                    DispatchQueue.global(qos: .userInitiated).async { [self] in
                        let target = NSAppleEventDescriptor(processIdentifier: pid)
                        let status = unsafe AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
                        lock.lock()
                        access = status == noErr ? .granted : .refused
                        lock.unlock()
                    }
                    return false
            }
        }

        /// What the app calls the window that is at `frame`.
        private func find(_ windowId: UInt32, at frame: CGRect?) -> NSAppleEventDescriptor? {
            guard let frame else { return nil }
            func isThere(_ descriptor: NSAppleEventDescriptor?) -> Bool {
                guard let found = descriptor.flatMap(rect) else { return false }
                return abs(found.minX - frame.minX) < 1.5 && abs(found.minY - frame.minY) < 1.5
                    && abs(found.maxX - frame.maxX) < 1.5 && abs(found.maxY - frame.maxY) < 1.5
            }
            // Most apps number their windows as the window server does.
            let own = NSAppleEventDescriptor(int32: Int32(truncatingIfNeeded: windowId))
            if isThere(send(event("getd", property("pbnd", of: window(own))))?.paramDescriptor(forKeyword: keyDirectObject)) { return own }
            // Others have numbers of their own: the window that is where this one is, if only one is.
            let list = code("list")
            guard let ids = send(event("getd", property("ID  ", of: everyWindow)))?.paramDescriptor(forKeyword: keyDirectObject)?.coerce(toDescriptorType: list),
                  let all = send(event("getd", property("pbnd", of: everyWindow)))?.paramDescriptor(forKeyword: keyDirectObject)?.coerce(toDescriptorType: list),
                  ids.numberOfItems == all.numberOfItems, ids.numberOfItems > 0 else { return nil }
            let there = (1 ... ids.numberOfItems).filter { isThere(all.atIndex($0)) }
            return there.count == 1 ? ids.atIndex(there[0]) : nil
        }

        // MARK: Apple events

        private func code(_ text: String) -> OSType { text.utf8.reduce(0) { $0 << 8 | OSType($1) } }

        private func event(_ id: String, _ object: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(
                eventClass: code("core"), eventID: code(id), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID),
            )
            event.setParam(object, forKeyword: keyDirectObject)
            return event
        }

        /// The app's answer, or nil when it did not do as asked.
        private func send(_ event: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
            guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: Self.patience) else { return nil }
            if let error = reply.paramDescriptor(forKeyword: code("errn")), error.int32Value != 0 { return nil }
            return reply
        }

        /// `<want> <data>` by `<form>`, in `container`: the way an Apple event names a thing.
        private func specifier(_ want: String, _ form: String, _ data: NSAppleEventDescriptor, in container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
            let record = NSAppleEventDescriptor.record()
            record.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: code("want"))
            record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
            record.setDescriptor(data, forKeyword: code("seld"))
            record.setDescriptor(container, forKeyword: code("from"))
            return record.coerce(toDescriptorType: code("obj ")) ?? record
        }

        private func window(_ name: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            specifier("cwin", "ID  ", name)
        }

        private var everyWindow: NSAppleEventDescriptor {
            var all = code("all ")
            let every = unsafe NSAppleEventDescriptor(descriptorType: code("abso"), bytes: &all, length: 4) ?? .null()
            return specifier("cwin", "indx", every)
        }

        private func property(_ name: String, of object: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            specifier("prop", "prop", NSAppleEventDescriptor(typeCode: code(name)), in: object)
        }

        /// The rectangle in an answer: an old QuickDraw one (top, left, bottom, right) or a
        /// list of left, top, right, bottom.
        private func rect(_ descriptor: NSAppleEventDescriptor) -> CGRect? {
            if descriptor.descriptorType == code("qdrt"), descriptor.data.count == 8 {
                let sides = descriptor.data.withUnsafeBytes { bytes in
                    (0 ..< 4).map { unsafe CGFloat(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
                }
                return CGRect(x: sides[1], y: sides[0], width: sides[3] - sides[1], height: sides[2] - sides[0])
            }
            guard let list = descriptor.coerce(toDescriptorType: code("list")), list.numberOfItems == 4 else { return nil }
            let sides = (1 ... 4).map { CGFloat(list.atIndex($0)?.int32Value ?? 0) }
            return CGRect(x: sides[0], y: sides[1], width: sides[2] - sides[0], height: sides[3] - sides[1])
        }
    }
#endif
