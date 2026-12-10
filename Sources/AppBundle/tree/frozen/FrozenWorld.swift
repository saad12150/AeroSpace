import AppKit
import Common

struct FrozenWorld: Codable, Equatable, Sendable {
    let workspaces: [FrozenWorkspace]
    let monitors: [FrozenMonitor]
    let windowIds: Set<UInt32>
}

extension FrozenWorld {
    @MainActor static var current: FrozenWorld {
        let allWs = Workspace.all
        return FrozenWorld(
            workspaces: allWs.map { FrozenWorkspace($0) },
            monitors: AppBundle.monitors.map(FrozenMonitor.init),
            windowIds: allWs.flatMap { collectAllWindowIdsRecursive($0) }.toSet(),
        )
    }

    func keepingWindows(_ predicate: (UInt32) -> Bool) -> FrozenWorld {
        FrozenWorld(
            workspaces: workspaces.map { $0.keepingWindows(predicate) },
            monitors: monitors,
            windowIds: windowIds.filter(predicate),
        )
    }

    @MainActor func restore() async throws {
        let monitors = AppBundle.monitors
        let topLeftCornerToMonitor = monitors.grouped { $0.rect.topLeftCorner }

        for frozenWorkspace in workspaces {
            let workspace = Workspace.get(byName: frozenWorkspace.name)
            _ = topLeftCornerToMonitor[frozenWorkspace.monitor.topLeftCorner]?
                .singleOrNil()?
                .setActiveWorkspace(workspace)
            for frozenWindow in frozenWorkspace.floatingWindows {
                MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
            }
            for frozenWindow in frozenWorkspace.macosUnconventionalWindows { // Will get fixed by normalizations
                MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
            }
            let prevRoot = workspace.rootTilingContainer // Save prevRoot into a variable to avoid it being garbage collected earlier than needed
            let potentialOrphans = prevRoot.allLeafWindowsRecursive
            prevRoot.unbindFromParent()
            restoreTreeRecursive(frozenContainer: frozenWorkspace.rootTilingNode, parent: workspace, index: INDEX_BIND_LAST)
            for window in (potentialOrphans - workspace.rootTilingContainer.allLeafWindowsRecursive) {
                try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
        }

        for monitor in self.monitors {
            _ = topLeftCornerToMonitor[monitor.topLeftCorner]?
                .singleOrNil()?
                .setActiveWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
        }
    }
}

@discardableResult
@MainActor
private func restoreTreeRecursive(frozenContainer: FrozenContainer, parent: NonLeafTreeNodeObject, index: Int) -> Bool {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: frozenContainer.weight,
        frozenContainer.orientation,
        frozenContainer.layout,
        index: index,
    )

    for (index, child) in frozenContainer.children.enumerated() {
        switch child {
            case .window(let w):
                // Stop the loop if can't find the window, because otherwise all the subsequent windows will have incorrect index
                guard let window = MacWindow.get(byId: w.id) else { return false }
                window.bind(to: container, adaptiveWeight: w.weight, index: index)
            case .container(let c):
                // There is no reason to continue
                if !restoreTreeRecursive(frozenContainer: c, parent: container, index: index) { return false }
        }
    }
    return true
}

func collectAllWindowIdsRecursive(_ node: TreeNode) -> [UInt32] {
    if let window = node as? Window { return [window.windowId] }
    var result = [UInt32]()
    for child in node.children {
        result += collectAllWindowIdsRecursive(child)
    }
    return result
}
