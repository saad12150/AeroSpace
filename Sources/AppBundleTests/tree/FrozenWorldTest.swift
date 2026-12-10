@testable import AppBundle
import Common
import Foundation
import XCTest

@MainActor
final class FrozenWorldTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    /// Z: h_tiles(1, v_accordion(2, 3)), floating 4. X: h_tiles(5)
    private func createWorld() -> FrozenWorld {
        let z = Workspace.get(byName: "Z")
        TestWindow.new(id: 1, parent: z.rootTilingContainer, adaptiveWeight: 3)
        TilingContainer(parent: z.rootTilingContainer, adaptiveWeight: 1, .v, .accordion, index: INDEX_BIND_LAST).apply {
            TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        TestWindow.new(id: 4, parent: z.floatingWindowsContainer)
        TestWindow.new(id: 5, parent: Workspace.get(byName: "X").rootTilingContainer)
        return FrozenWorld.current
    }

    private func moveAllWindowsToStartupWorkspace() {
        let startup = Workspace.get(byName: "1")
        for window in Workspace.all.flatMap(\.allLeafWindowsRecursive) {
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        for name in ["Z", "X"] {
            Workspace.get(byName: name).rootTilingContainer.unbindFromParent()
        }
    }

    func testJsonRoundTrip() throws {
        let world = createWorld()
        assertEquals(try JSONDecoder().decode(FrozenWorld.self, from: JSONEncoder().encode(world)), world)
    }

    func testRestore() async throws {
        let world = createWorld()
        func frozen(_ name: String) -> FrozenWorkspace? { world.workspaces.first { $0.name == name } }
        moveAllWindowsToStartupWorkspace()
        assertNotEquals(FrozenWorkspace(Workspace.get(byName: "Z")), frozen("Z"))

        try await world.restore()

        // Frozen workspaces contain layouts, orientations and weights
        assertEquals(FrozenWorkspace(Workspace.get(byName: "Z")).rootTilingNode, frozen("Z")?.rootTilingNode)
        assertEquals(FrozenWorkspace(Workspace.get(byName: "X")).rootTilingNode, frozen("X")?.rootTilingNode)
        assertEquals(Workspace.get(byName: "Z").floatingWindows.map(\.windowId), [4])
        assertEquals(Workspace.get(byName: "1").allLeafWindowsRecursive, [])
    }

    func testRestore_windowThatWasClosedInTheMeantime_doesNotAffectOtherWindows() async throws {
        let world = createWorld()
        moveAllWindowsToStartupWorkspace()
        Window.get(byId: 1)?.unbindFromParent()
        Window.get(byId: 2)?.unbindFromParent()

        try await world.keepingWindows { Window.get(byId: $0) != nil }.restore()

        assertEquals(Workspace.get(byName: "Z").allLeafWindowsRecursive.map(\.windowId).sorted(), [3, 4])
        assertEquals(Workspace.get(byName: "X").allLeafWindowsRecursive.map(\.windowId), [5])
        assertEquals(Workspace.get(byName: "1").allLeafWindowsRecursive, [])
    }

    func testRestore_unknownWindow_staysOnItsWorkspace() async throws {
        let world = createWorld()
        moveAllWindowsToStartupWorkspace()
        TestWindow.new(id: 6, parent: Workspace.get(byName: "1").rootTilingContainer)

        try await world.restore()

        assertEquals(Workspace.get(byName: "1").allLeafWindowsRecursive.map(\.windowId), [6])
    }
}
