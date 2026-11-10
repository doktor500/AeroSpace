import AppKit
import Common

#if AEROSPACE_EMBEDDED

    /// Whether the engine goes along with an `NSApplication.terminate` call.
    ///
    /// Space Cube stops the engine with SIGTERM, which never goes through `terminate`. What does
    /// is a quit Apple event (logout, restart, shut down), and AppKit quitting the engine on its
    /// own: it did so each time the screen was unlocked, and every window then went to the first
    /// workspace of the engine started in its place.
    func engineShouldQuit(appleEventId: AEEventID?) -> Bool {
        appleEventId == AEEventID(kAEQuitApplication)
    }

    /// Keeps the engine running when AppKit tries to quit it without being asked to.
    public final class EngineAppDelegate: NSObject, NSApplicationDelegate {
        public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            let appleEventId = NSAppleEventManager.shared().currentAppleEvent?.eventID
            if engineShouldQuit(appleEventId: appleEventId) { return .terminateNow }
            eprint("Ignored a request to quit that did not come from a quit Apple event")
            return .terminateCancel
        }
    }
#endif
