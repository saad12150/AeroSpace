@testable import AppBundle
import Common
import XCTest

@MainActor
final class MonitorActiveWorkspaceTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    // https://github.com/nikitabobko/AeroSpace/issues/506
    // A monitor that was disconnected after the caller had read the list of monitors.
    // It used to crash with a stack overflow
    func testDisconnectedMonitor_fallsBackToClosestConnectedMonitor() {
        let connected = mainMonitor.activeWorkspace
        let disconnectedMonitors = [
            DisconnectedMonitor(topLeftX: 1920, topLeftY: 0),
            DisconnectedMonitor(topLeftX: -1920, topLeftY: 0),
            DisconnectedMonitor(topLeftX: 0, topLeftY: -1080),
        ]
        for monitor in disconnectedMonitors {
            assertEquals(monitor.activeWorkspace, connected)
        }
        assertEquals(mainMonitor.activeWorkspace, connected)
        assertEquals(Workspace.all.filter(\.isVisible), [connected])
    }
}

private struct DisconnectedMonitor: Monitor {
    let monitorAppKitNsScreenScreensId = 2
    let name = "Disconnected Monitor"
    let rect: Rect
    let isMain = false
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }

    init(topLeftX: CGFloat, topLeftY: CGFloat) {
        rect = Rect(topLeftX: topLeftX, topLeftY: topLeftY, width: 1920, height: 1080)
    }
}
