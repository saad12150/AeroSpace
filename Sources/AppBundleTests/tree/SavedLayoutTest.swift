@testable import AppBundle
import Common
import Foundation
import XCTest

@MainActor
final class SavedLayoutTest: XCTestCase {
    private var dir: URL = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        setUpWorkspacesForTests()
        dir = FileManager.default.temporaryDirectory.appending(component: "SavedLayoutTest-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func createLayout() -> SavedLayout {
        let workspace = Workspace.get(byName: "Z")
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        var memory = WindowMemory()
        memory.update(
            open: [1, 2].map { WindowRecord(windowId: $0, pid: 100, bundleId: "slack", title: nil, workspace: "Z") },
            now: Date(timeIntervalSince1970: 1_000_000),
        )
        return SavedLayout(
            bootId: "boot",
            savedAt: Date(timeIntervalSince1970: 1_000_000),
            world: .current,
            hiddenPositions: [2: CGPoint(x: 0.25, y: 0.5)],
            memory: memory,
        )
    }

    func testWriteAndRead() throws {
        let layout = createLayout()
        let file = dir.appending(component: "layout.json")
        try layout.write(to: file)
        assertEquals(SavedLayout.read(from: file), layout)
        let permissions = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        assertEquals(permissions, 0o700) // The file contains window titles
    }

    func testRead_missingOrDamagedFile() throws {
        let file = dir.appending(component: "layout.json")
        assertNil(SavedLayout.read(from: file))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ damaged".utf8).write(to: file)
        assertNil(SavedLayout.read(from: file))
    }

    func testWorldToRestore_sameWindows() {
        let layout = createLayout()
        assertEquals(layout.worldToRestore(bootId: "boot") { _ in 100 }, layout.world)
    }

    func testWorldToRestore_windowIdBelongsToAnotherProcess() {
        let world = createLayout().worldToRestore(bootId: "boot") { $0 == 1 ? 100 : 999 }
        assertEquals(world?.windowIds, [1])
    }

    func testWorldToRestore_nothingIsLeft() {
        assertNil(createLayout().worldToRestore(bootId: "boot") { _ in nil })
    }

    func testWorldToRestore_afterReboot() { // Window ids and pids are reused
        assertNil(createLayout().worldToRestore(bootId: "another boot") { _ in 100 })
    }

    func testWorkspaceOfWindow() {
        let layout = createLayout()
        assertEquals(layout.workspaceOfWindow(1, pid: 100, bootId: "boot"), "Z")
        assertNil(layout.workspaceOfWindow(1, pid: 999, bootId: "boot"))
        assertNil(layout.workspaceOfWindow(3, pid: 100, bootId: "boot"))
        assertNil(layout.workspaceOfWindow(1, pid: 100, bootId: "another boot"))
    }
}
