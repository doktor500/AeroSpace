#if AEROSPACE_EMBEDDED
    import Foundation

    /// A ⌘Tab Space Cube turns its cube for: the engine stays on the workspace it began on
    /// until Space Cube covers the screen.
    ///
    /// macOS focuses the switcher's pick the moment ⌘ comes up, and the engine follows it to
    /// its workspace at once. Space Cube covers the screen with a picture of the workspace left
    /// and turns from it, but a quick ⌘Tab came up before that picture was taken: the switch
    /// came first, and Space Cube let it stand, with no cube (22 Nov).
    ///
    /// Space Cube writes in `url` until when it holds the focus (seconds since 1970) as ⌘Tab
    /// goes down, and removes it once its cover shows. Meanwhile the engine does not follow
    /// macOS's focus to a window on another workspace (`updateFocusCache`); the first refresh
    /// after does. The time runs out by itself, should Space Cube never remove it.
    enum FocusHold {
        /// The longest a hold can last, whatever is written.
        static let longest: TimeInterval = 5

        static var url: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Space Cube/focus-held")
        }

        /// Whether Space Cube holds the focus now. Read on every refresh, so a hold takes and
        /// ends on the next one.
        static func holds() -> Bool {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return holds(text, at: Date().timeIntervalSince1970)
        }

        static func holds(_ text: String, at now: TimeInterval) -> Bool {
            guard let until = TimeInterval(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
            return now < until && until - now <= longest
        }
    }
#endif
