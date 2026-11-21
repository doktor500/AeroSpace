import AppKit

extension Workspace {
    @MainActor
    func layoutWorkspace() async throws {
        if isEffectivelyEmpty { return }
        let rect = workspaceMonitor.visibleRectPaddedByOuterGaps
        // If monitors are aligned vertically and the monitor below has smaller width, then macOS may not allow the
        // window on the upper monitor to take full width. rect.height - 1 resolves this problem
        // But I also faced this problem in monitors horizontal configuration. ¯\_(ツ)_/¯
        try await layoutRecursive(rect.topLeftCorner, width: rect.width, height: rect.height - 1, virtual: rect, LayoutContext(self))
    }
}

#if AEROSPACE_EMBEDDED
    extension Workspace {
        /// The size each tiling window of this workspace gets once the workspace is on screen,
        /// by window id. A window moved here from another workspace keeps its old size while
        /// the workspace is away; parked at this size instead, it is pictured as it will look
        /// (Space Cube's cube faces) and only has to move when the workspace comes on screen.
        /// Floating and fullscreen windows are left out. Sets no frame and no layout rect.
        @MainActor
        func parkedSizes() async throws -> [UInt32: CGSize] {
            if isEffectivelyEmpty { return [:] }
            let rect = workspaceMonitor.visibleRectPaddedByOuterGaps
            let sizes = ParkedSizes()
            var context = LayoutContext(self)
            context.parked = sizes
            // As `layoutWorkspace`, height less one.
            try await rootTilingContainer.layoutRecursive(rect.topLeftCorner, width: rect.width, height: rect.height - 1, virtual: rect, context)
            return sizes.byWindow
        }
    }

    /// Where `parkedSizes` collects the sizes as the layout walks the tree.
    private final class ParkedSizes {
        var byWindow: [UInt32: CGSize] = [:]
    }
#endif

extension TreeNode {
    @MainActor
    fileprivate func layoutRecursive(_ point: CGPoint, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let physicalRect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        switch nodeCases {
            case .workspace(let workspace):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                try await workspace.rootTilingContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
                try await workspace.floatingWindowsContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .floatingWindowsContainer(let container):
                for window in container.children.filterIsInstance(of: Window.self) {
                    window.lastAppliedLayoutPhysicalRect = nil
                    window.lastAppliedLayoutVirtualRect = nil
                    try await window.layoutFloatingWindow(context)
                }
            case .window(let window):
                #if AEROSPACE_EMBEDDED
                    if let parked = context.parked {
                        if !window.isFullscreen { parked.byWindow[window.windowId] = CGSize(width: width, height: height) }
                        return
                    }
                #endif
                if window.windowId != currentlyManipulatedWithMouseWindowId {
                    lastAppliedLayoutVirtualRect = virtual
                    if window.isFullscreen && window == context.workspace.rootTilingContainer.mostRecentWindowRecursive {
                        lastAppliedLayoutPhysicalRect = nil
                        window.layoutFullscreen(context)
                    } else {
                        lastAppliedLayoutPhysicalRect = physicalRect
                        window.isFullscreen = false
                        window.layoutAxFrame(point, CGSize(width: width, height: height))
                    }
                }
            case .tilingContainer(let container):
                #if AEROSPACE_EMBEDDED
                    let parked = context.parked != nil
                #else
                    let parked = false
                #endif
                if !parked {
                    lastAppliedLayoutPhysicalRect = physicalRect
                    lastAppliedLayoutVirtualRect = virtual
                }
                switch container.layout {
                    case .tiles:
                        try await container.layoutTiles(point, width: width, height: height, virtual: virtual, context)
                    case .accordion:
                        try await container.layoutAccordion(point, width: width, height: height, virtual: virtual, context)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return // Nothing to do for weirdos
        }
    }
}

private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    #if AEROSPACE_EMBEDDED
        /// Set by `parkedSizes`: the windows' sizes are collected here, nothing is laid out.
        var parked: ParkedSizes?
    #endif

    @MainActor
    init(_ workspace: Workspace) {
        self.workspace = workspace
        self.resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitor)
    }
}

extension Window {
    @MainActor
    fileprivate func layoutFloatingWindow(_ context: LayoutContext) async throws {
        let workspace = context.workspace
        let windowRect = try await getAxRect(.cancellable) // Probably not idempotent
        #if AEROSPACE_EMBEDDED
            if centersOnNextLayout {
                // Just floated from the tiles: its floating size, in the middle of its screen.
                centersOnNextLayout = false
                if let windowRect {
                    let visible = workspace.workspaceMonitor.visibleRect
                    let size = FloatingPlacement.size(lastFloatingSize ?? windowRect.size, in: visible)
                    layoutAxFrame(FloatingPlacement.topLeft(of: size, in: visible), size)
                    return
                }
            }
        #endif
        let currentMonitor = windowRect?.center.monitorApproximation
        if let currentMonitor, let windowRect, workspace != currentMonitor.activeWorkspace {
            let windowTopLeftCorner = windowRect.topLeftCorner
            let xProportion = (windowTopLeftCorner.x - currentMonitor.visibleRect.topLeftX) / currentMonitor.visibleRect.width
            let yProportion = (windowTopLeftCorner.y - currentMonitor.visibleRect.topLeftY) / currentMonitor.visibleRect.height

            let workspaceRect = workspace.workspaceMonitor.visibleRect
            var newX = workspaceRect.topLeftX + xProportion * workspaceRect.width
            var newY = workspaceRect.topLeftY + yProportion * workspaceRect.height

            let windowWidth = windowRect.width
            let windowHeight = windowRect.height
            newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
            newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

            setAxFrame(CGPoint(x: newX, y: newY), nil)
        }
        if isFullscreen {
            layoutFullscreen(context)
            isFullscreen = false
        }
    }

    @MainActor
    fileprivate func layoutFullscreen(_ context: LayoutContext) {
        let monitorRect = noOuterGapsInFullscreen
            ? context.workspace.workspaceMonitor.visibleRect
            : context.workspace.workspaceMonitor.visibleRectPaddedByOuterGaps
        layoutAxFrame(monitorRect.topLeftCorner, CGSize(width: monitorRect.width, height: monitorRect.height))
    }
}

extension TilingContainer {
    @MainActor
    fileprivate func layoutTiles(_ point: CGPoint, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        var point = point
        var virtualPoint = virtual.topLeftCorner

        guard let delta = ((orientation == .h ? width : height) - CGFloat(children.sumOfDouble { $0.getWeight(orientation) }))
            .div(children.count) else { return }

        let lastIndex = children.indices.last
        #if AEROSPACE_EMBEDDED
            // The weights are the tiles as they are wished. A window that cannot be as small as
            // its tile gets the room it needs from the others, for as long as that is so
            // (`fittedSizes`): the weights stay.
            for child in children { child.setWeight(orientation, child.getWeight(orientation) + delta) }
            let rawGap = context.resolvedGaps.inner.get(orientation).toDouble()
            let least = children.enumerated().map { i, child -> CGFloat in
                let length = child.leastLength(along: orientation, gaps: context.resolvedGaps)
                return length > 0 ? length + rawGap - (i == 0 ? rawGap / 2 : 0) - (i == lastIndex ? rawGap / 2 : 0) : 0
            }
            let sizes = fittedSizes(children.map { $0.getWeight(orientation) }, least: least)
        #endif
        for (i, child) in children.enumerated() {
            #if AEROSPACE_EMBEDDED
                let size = sizes[i]
            #else
                child.setWeight(orientation, child.getWeight(orientation) + delta)
                let size = child.getWeight(orientation)
                let rawGap = context.resolvedGaps.inner.get(orientation).toDouble()
            #endif
            // Gaps. Consider 4 cases:
            // 1. Multiple children. Layout first child
            // 2. Multiple children. Layout last child
            // 3. Multiple children. Layout child in the middle
            // 4. Single child   let rawGap = gaps.inner.get(orientation).toDouble()
            let gap = rawGap - (i == 0 ? rawGap / 2 : 0) - (i == lastIndex ? rawGap / 2 : 0)
            try await child.layoutRecursive(
                i == 0 ? point : point.addingOffset(orientation, rawGap / 2),
                width: orientation == .h ? size - gap : width,
                height: orientation == .v ? size - gap : height,
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: orientation == .h ? size : width,
                    height: orientation == .v ? size : height,
                ),
                context,
            )
            virtualPoint = orientation == .h ? virtualPoint.addingXOffset(size) : virtualPoint.addingYOffset(size)
            point = orientation == .h ? point.addingXOffset(size) : point.addingYOffset(size)
        }
    }

    @MainActor
    fileprivate func layoutAccordion(_ point: CGPoint, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        guard let mruIndex: Int = mostRecentChild?.ownIndex else { return }
        #if AEROSPACE_EMBEDDED
            // Every window keeps a pleat, and its place whichever is in front (`AccordionPleats`).
            let length = orientation == .h ? width : height
            let room = AccordionPleats.room(count: children.count, pleat: CGFloat(config.accordionPadding), most: CGFloat(config.accordionMaxPadding))
            let spans = AccordionPleats.spans(count: children.count, length: length, room: room)
            for (child, span) in zip(children, spans) {
                switch orientation {
                    case .h:
                        try await child.layoutRecursive(point + CGPoint(x: span.offset, y: 0), width: span.length, height: height, virtual: virtual, context)
                    case .v:
                        try await child.layoutRecursive(point + CGPoint(x: 0, y: span.offset), width: width, height: span.length, virtual: virtual, context)
                }
            }
            if context.parked == nil { AccordionStack.keepInOrder(self, focus: mruIndex) }
        #else
        for (index, child) in children.enumerated() {
            let padding = CGFloat(config.accordionPadding)
            let (lPadding, rPadding): (CGFloat, CGFloat) = switch index {
                case 0 where children.count == 1: (0, 0)
                case 0:                           (0, padding)
                case children.indices.last:       (padding, 0)
                case mruIndex - 1:                (0, 2 * padding)
                case mruIndex + 1:                (2 * padding, 0)
                default:                          (padding, padding)
            }
            switch orientation {
                case .h:
                    try await child.layoutRecursive(
                        point + CGPoint(x: lPadding, y: 0),
                        width: width - rPadding - lPadding,
                        height: height,
                        virtual: virtual,
                        context,
                    )
                case .v:
                    try await child.layoutRecursive(
                        point + CGPoint(x: 0, y: lPadding),
                        width: width,
                        height: height - lPadding - rPadding,
                        virtual: virtual,
                        context,
                    )
            }
        }
        #endif
    }
}
