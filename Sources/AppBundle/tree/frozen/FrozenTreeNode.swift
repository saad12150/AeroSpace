import AppKit
import Common

enum FrozenTreeNode: Codable, Equatable, Sendable {
    case container(FrozenContainer)
    case window(FrozenWindow)
}

struct FrozenContainer: Codable, Equatable, Sendable {
    private(set) var children: [FrozenTreeNode]
    let layout: Layout
    let orientation: Orientation
    let weight: CGFloat

    @MainActor init(_ container: TilingContainer) {
        children = container.children.map {
            switch $0.nodeCases {
                case .window(let w): .window(FrozenWindow(w))
                case .tilingContainer(let c): .container(FrozenContainer(c))
                case .workspace,
                     .floatingWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosPopupWindowsContainer:
                    illegalChildParentRelation(child: $0, parent: container)
            }
        }
        layout = container.layout
        orientation = container.orientation
        weight = getWeightOrNil(container) ?? 1
    }

    func keepingWindows(_ predicate: (UInt32) -> Bool) -> FrozenContainer {
        var result = self
        result.children = children.compactMap { child in
            switch child {
                case .window(let w): return predicate(w.id) ? child : nil
                case .container(let c):
                    let filtered = c.keepingWindows(predicate)
                    return filtered.children.isEmpty ? nil : .container(filtered)
            }
        }
        return result
    }
}

struct FrozenWindow: Codable, Equatable, Sendable {
    let id: UInt32
    let weight: CGFloat

    @MainActor init(_ window: Window) {
        id = window.windowId
        weight = getWeightOrNil(window) ?? 1
    }
}

@MainActor private func getWeightOrNil(_ node: TreeNode) -> CGFloat? {
    ((node.parent as? TilingContainer)?.orientation).map { node.getWeight($0) }
}
