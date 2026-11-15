import AppKit
import Common

struct JoinWithCommand: Command {
    let args: JoinWithCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        let direction = args.direction.val
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let currentWindow = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        guard let (parent, ownIndex) = currentWindow.closestParent(hasChildrenInDirection: direction, withLayout: nil) else {
            return .fail(io.err("No windows in the specified direction"))
        }
        let joinWithTarget = parent.children[ownIndex + direction.focusOffset]
        #if AEROSPACE_EMBEDDED
            if let above = parent.containerAJoinFoldsBackInto(currentWindow) {
                joinSideBySide(currentWindow, joinWithTarget, in: above, insteadOf: parent)
                return .succ
            }
            // The pair gets the room the two had, so the windows beside them stay as they are.
            // A window that comes from further in has none of its own here: its container keeps it.
            let ownRoom = currentWindow.parent === parent ? currentWindow.getWeight(parent.orientation) : 0
        #else
            let ownRoom: CGFloat = 0
        #endif
        let prevBinding = joinWithTarget.unbindFromParent()
        let newParent = TilingContainer(
            parent: parent,
            adaptiveWeight: prevBinding.adaptiveWeight + ownRoom,
            parent.orientation.opposite,
            .tiles,
            index: prevBinding.index,
        )
        currentWindow.unbindFromParent()

        joinWithTarget.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: 0)
        currentWindow.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: direction.isPositive ? 0 : INDEX_BIND_LAST)
        return .succ
    }

    #if AEROSPACE_EMBEDDED
        /// Puts `window` and `target`, all that `parent` holds, in the container above it, each in
        /// half the room `parent` had: what the join comes to in a normalized tree.
        @MainActor
        private func joinSideBySide(_ window: Window, _ target: TreeNode, in above: TilingContainer, insteadOf parent: TilingContainer) {
            let room = parent.unbindFromParent()
            let half = room.adaptiveWeight / 2
            // A target that is itself a row in a row (or a column in a column) joins as it lies,
            // its nodes keeping their shares of its half. Left whole, the normalization would turn
            // it the other way.
            var joined = [(node: target, weight: half)]
            var mostRecent: TreeNode? = nil
            if let nested = target as? TilingContainer, nested.orientation == above.orientation, nested.layout == .tiles {
                let total = CGFloat(nested.children.sumOfDouble { $0.getWeight(nested.orientation) })
                if total > 0 {
                    mostRecent = nested.mostRecentChild
                    joined = nested.children.map { ($0, half * $0.getWeight(nested.orientation) / total) }
                }
            }
            var index = room.index
            for (node, weight) in joined {
                node.bind(to: above, adaptiveWeight: weight, index: index)
                index += 1
            }
            // Binding a node makes it the most recent one: the one that was is again, then the window.
            mostRecent?.markAsMostRecentChild()
            window.bind(to: above, adaptiveWeight: half, index: args.direction.val.isPositive ? room.index : index)
        }
    #endif
}

#if AEROSPACE_EMBEDDED
    extension TilingContainer {
        /// The container above this one, if joining `window` with the one node beside it here
        /// would change nothing. Such a join leaves this container holding only the new one, which
        /// lies the way the container above does. The normalizations then put the new one in this
        /// one's place and turn it the other way, and the two nodes are back as they were.
        @MainActor
        fileprivate func containerAJoinFoldsBackInto(_ window: Window) -> TilingContainer? {
            guard config.enableNormalizationFlattenContainers,
                  config.enableNormalizationOppositeOrientationForNestedContainers,
                  children.count == 2, window.parent === self,
                  let above = parent as? TilingContainer, above.orientation != orientation
            else { return nil }
            return above
        }
    }
#endif
