@testable import AppBundle
import Foundation
import XCTest

final class WindowMemoryTest: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func record(_ id: UInt32, _ workspace: String) -> WindowRecord { record(id, "slack", workspace) }
    private func record(_ id: UInt32, pid: Int32 = 100, _ bundleId: String, title: String? = nil, _ workspace: String) -> WindowRecord {
        WindowRecord(windowId: id, pid: pid, bundleId: bundleId, title: title, workspace: workspace)
    }

    func testRelaunchedApp_returnsToItsWorkspace() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.update(open: [], now: t0 + 5)
        assertEquals(memory.claimWorkspace(bundleId: "slack", pid: 200, title: nil, now: t0 + 60), "Z")
    }

    func testRecordIsClaimedOnlyOnce() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.update(open: [], now: t0 + 5)
        _ = memory.claimWorkspace(bundleId: "slack", pid: 200, title: nil, now: t0 + 60)
        assertNil(memory.claimWorkspace(bundleId: "slack", pid: 200, title: nil, now: t0 + 61))
    }

    func testNewWindowOfRunningApp_isNotMoved() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.update(open: [], now: t0 + 5) // cmd-w. The app is still running
        assertNil(memory.claimWorkspace(bundleId: "slack", pid: 100, title: nil, now: t0 + 60))
    }

    func testOtherApp_isNotMoved() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.update(open: [], now: t0 + 5)
        assertNil(memory.claimWorkspace(bundleId: "mail", pid: 200, title: nil, now: t0 + 60))
        assertNil(memory.claimWorkspace(bundleId: nil, pid: 201, title: nil, now: t0 + 60))
    }

    func testSeveralWindows_areMatchedByTitle() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "dia", title: "Work", "A"), record(2, "dia", title: "Home", "Q")], now: t0)
        memory.update(open: [], now: t0 + 5)
        assertTrue(memory.isTitleNeeded(bundleId: "dia", pid: 200, now: t0 + 60))
        assertEquals(memory.claimWorkspace(bundleId: "dia", pid: 200, title: "Home", now: t0 + 60), "Q")
        assertFalse(memory.isTitleNeeded(bundleId: "dia", pid: 200, now: t0 + 60))
        assertEquals(memory.claimWorkspace(bundleId: "dia", pid: 200, title: "", now: t0 + 60), "A")
    }

    func testSeveralWindows_unknownTitles_areMatchedByCreationOrder() {
        var memory = WindowMemory()
        memory.update(open: [record(2, "dia", title: "Home", "Q"), record(1, "dia", title: "Work", "A")], now: t0)
        memory.update(open: [], now: t0 + 5)
        assertEquals(memory.claimWorkspace(bundleId: "dia", pid: 200, title: "New Tab", now: t0 + 60), "A")
        assertEquals(memory.claimWorkspace(bundleId: "dia", pid: 200, title: "New Tab", now: t0 + 60), "Q")
    }

    func testOnlyWindowsClosedTogetherWithTheLastOne_areRemembered() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "dia", "A"), record(2, "dia", "Q")], now: t0)
        memory.update(open: [record(2, "dia", "Q")], now: t0 + 10) // Closed long before the app quit
        memory.update(open: [], now: t0 + 1000)
        assertEquals(memory.claimWorkspace(bundleId: "dia", pid: 200, title: nil, now: t0 + 2000), "Q")
        assertNil(memory.claimWorkspace(bundleId: "dia", pid: 200, title: nil, now: t0 + 2000))
    }

    func testLeftover_isNotClaimedLongAfterTheLaunch() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "dia", "A"), record(2, "dia", "Q")], now: t0)
        memory.update(open: [], now: t0 + 5)
        assertEquals(memory.claimWorkspace(bundleId: "dia", pid: 200, title: nil, now: t0 + 60), "A")
        memory.update(open: [record(3, pid: 200, "dia", "A")], now: t0 + 61)
        assertNil(memory.claimWorkspace(bundleId: "dia", pid: 200, title: nil, now: t0 + 600)) // cmd-n
        memory.update(open: [record(3, pid: 200, "dia", "A")], now: t0 + 601)
        assertEquals(memory.closed, [])
    }

    func testWindowThatCameBack_isNotClosed() { // Lock screen
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.update(open: [], now: t0 + 5)
        memory.update(open: [record(1, "Z")], now: t0 + 10)
        assertEquals(memory.closed, [])
    }

    func testOldRecords_areForgotten() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.update(open: [], now: t0 + 5)
        memory.update(open: [], now: t0 + 31 * 24 * 60 * 60)
        assertEquals(memory.closed, [])
    }

    func testAnotherInstanceOfTheAppIsStillOpen_windowIsNotMoved() { // E.g. terminals with one process per window
        var memory = WindowMemory()
        memory.update(open: [record(1, pid: 100, "term", "P"), record(2, pid: 101, "term", "S")], now: t0)
        memory.update(open: [record(2, pid: 101, "term", "S")], now: t0 + 5)
        assertNil(memory.claimWorkspace(bundleId: "term", pid: 200, title: nil, now: t0 + 60))
    }

    func testAppRelaunchedBeforeTheNextUpdate_returnsToItsWorkspace() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z")], now: t0)
        memory.closeWindowsOfTerminatedApps(now: t0 + 1) { _ in false }
        assertEquals(memory.claimWorkspace(bundleId: "slack", pid: 200, title: nil, now: t0 + 1), "Z")
    }

    func testReboot_allWindowsCanBeClaimed_evenIfPidIsReused() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z"), record(2, pid: 101, "mail", "X")], now: t0)
        memory.update(open: [record(2, pid: 101, "mail", "X")], now: t0 + 5) // macOS quits apps one by one
        memory = memory.restored(savedAt: t0 + 5, isSameBoot: false, isAppRunning: { _ in true })
        assertEquals(memory.open, [])
        assertEquals(memory.claimWorkspace(bundleId: "slack", pid: 100, title: nil, now: t0 + 600), "Z")
        assertEquals(memory.claimWorkspace(bundleId: "mail", pid: 101, title: nil, now: t0 + 600), "X")
    }

    func testReboot_windowsOfOneAppThatWereClosedOneByOne_areAllRemembered() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "dia", "A"), record(2, "dia", "Q")], now: t0)
        memory.update(open: [record(2, "dia", "Q")], now: t0 + 5)
        memory = memory.restored(savedAt: t0 + 5, isSameBoot: false, isAppRunning: { _ in true })
        assertEquals(memory.closed.map(\.workspace).sorted(), ["A", "Q"])
    }

    func testAeroSpaceRestart_windowsOfRunningAppsStayOpen() {
        var memory = WindowMemory()
        memory.update(open: [record(1, "Z"), record(2, pid: 101, "mail", "X")], now: t0)
        memory = memory.restored(savedAt: t0, isSameBoot: true, isAppRunning: { $0.pid == 100 })
        assertEquals(memory.open.map(\.windowId), [1])
        assertEquals(memory.closed.map(\.windowId), [2])
    }
}
