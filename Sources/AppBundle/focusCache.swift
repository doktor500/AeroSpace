@MainActor private var lastKnownNativeFocusedWindowId: UInt32? = nil

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return
    }
    #if AEROSPACE_EMBEDDED
        // Followed once Space Cube covers the switch, on a refresh after (see `FocusHold`).
        if let nativeFocused, nativeFocused.windowId != lastKnownNativeFocusedWindowId,
           nativeFocused.nodeWorkspace != focus.workspace, FocusHold.holds()
        {
            return
        }
    #endif
    if nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        _ = nativeFocused?.focusWindow()
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
    }
    nativeFocused?.macAppUnsafe.lastNativeFocusedWindowId = nativeFocused?.windowId
}
