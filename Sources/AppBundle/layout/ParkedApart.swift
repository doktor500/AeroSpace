#if AEROSPACE_EMBEDDED
    import Foundation

    /// Windows Space Cube plays from while their workspace is off screen: the screen behind its
    /// switcher plays the windows of the workspace it opened on while it peeks at the others.
    ///
    /// Every parked window shares one corner, a sliver of each showing, and a window parked on
    /// top of the others covers their slivers whole when its app keeps more of it on screen.
    /// macOS then counts the windows under it as hidden, and their apps (browsers) stop drawing
    /// them: the video Space Cube plays freezes. These are parked in the other bottom corner,
    /// alone, where nothing parked later covers them (see `hideCorners`).
    ///
    /// Space Cube lists their ids in `url`, one a line, before it switches away from them, and
    /// empties it once they are back on screen. Read on every layout pass, so a switch parks
    /// them apart in the same pass that puts them away.
    enum ParkedApart {
        static var url: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Space Cube/parked-apart")
        }

        /// The ids listed now, none without the file.
        static func ids() -> Set<UInt32> {
            parse((try? String(contentsOf: url, encoding: .utf8)) ?? "")
        }

        static func parse(_ text: String) -> Set<UInt32> {
            Set(text.split(whereSeparator: \.isWhitespace).compactMap { UInt32($0) })
        }
    }
#endif
