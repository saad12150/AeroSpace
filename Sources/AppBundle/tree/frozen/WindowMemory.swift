import Foundation

struct WindowRecord: Codable, Equatable, Sendable {
    let windowId: UInt32
    /// nil if the process is from one of the previous boots. Pids are reused after reboot
    var pid: Int32?
    let bundleId: String?
    let title: String?
    let workspace: String
    var closedAt: Date? = nil
}

/// Remembers workspaces of closed windows, to put the windows back once their app is launched again.
///
/// Window ids don't survive the relaunch of the app, that's why windows are matched by bundle id and title
struct WindowMemory: Codable, Equatable, Sendable {
    private(set) var open: [WindowRecord] = []
    private(set) var closed: [WindowRecord] = []
    private var launches: [AppLaunch] = []

    private struct AppLaunch: Codable, Equatable, Sendable {
        let pid: Int32
        let bundleId: String
        let date: Date
    }

    /// Windows of the app that quits don't disappear at exactly the same moment
    private static let quitDuration: TimeInterval = 30
    /// Windows that the app opens later than that are new windows, not the reopened ones
    private static let launchDuration: TimeInterval = 60
    private static let maxAge: TimeInterval = 30 * 24 * 60 * 60

    mutating func update(open newOpen: [WindowRecord], now: Date) {
        let newIds = newOpen.map(\.windowId).toSet()
        let disappeared = open.filter { !newIds.contains($0.windowId) }
        open = newOpen
        close(disappeared, at: now)
        closed.removeAll { record in
            // The window came back. E.g. it was minimized
            open.contains { $0.windowId == record.windowId && $0.pid == record.pid } ||
                record.closedAt.map { now.timeIntervalSince($0) > Self.maxAge } == true
        }

        let finishedLaunches = launches.filter { now.timeIntervalSince($0.date) > Self.launchDuration }
        closed.removeAll { record in
            finishedLaunches.contains { $0.bundleId == record.bundleId && $0.pid != record.pid }
        }
        launches.removeAll { finishedLaunches.contains($0) }
    }

    mutating func closeWindowsOfTerminatedApps(now: Date, isAppRunning: (WindowRecord) -> Bool) {
        let terminated = open.filter { !isAppRunning($0) }
        open.removeAll { terminated.contains($0) }
        close(terminated, at: now)
    }

    /// The memory that was loaded from the disk
    func restored(savedAt: Date, isSameBoot: Bool, isAppRunning: (WindowRecord) -> Bool) -> WindowMemory {
        var result = self
        result.closeWindowsOfTerminatedApps(now: savedAt) { isSameBoot && isAppRunning($0) }
        if !isSameBoot {
            result.launches = []
            for i in result.closed.indices {
                result.closed[i].pid = nil
            }
        }
        return result
    }

    func isTitleNeeded(bundleId: String?, pid: Int32, now: Date) -> Bool {
        candidates(bundleId: bundleId, pid: pid, now: now).count > 1
    }

    /// Returns the workspace for the new window. Every closed window is used only once
    mutating func claimWorkspace(bundleId: String?, pid: Int32, title: String?, now: Date) -> String? {
        let candidates = candidates(bundleId: bundleId, pid: pid, now: now)
        guard let bundleId,
              let record = candidates.first(where: { title?.isEmpty == false && $0.title == title }) ?? candidates.first
        else { return nil }
        if !launches.contains(where: { $0.pid == pid }) {
            launches.append(AppLaunch(pid: pid, bundleId: bundleId, date: now))
        }
        closed.removeAll { $0 == record }
        return record.workspace
    }

    private func candidates(bundleId: String?, pid: Int32, now: Date) -> [WindowRecord] {
        guard let bundleId else { return [] }
        if launches.contains(where: { $0.pid == pid && now.timeIntervalSince($0.date) > Self.launchDuration }) { return [] }
        // It's one more instance of the running app, not a relaunch
        if open.contains(where: { $0.bundleId == bundleId && $0.pid != pid }) { return [] }
        return closed
            .filter { $0.bundleId == bundleId && $0.pid != pid }
            .sorted { $0.windowId < $1.windowId } // Creation order
    }

    private mutating func close(_ records: [WindowRecord], at date: Date) {
        closed += records.map { record in
            var record = record
            record.closedAt = date
            return record
        }
        for pid in records.map(\.pid).toSet() where !open.contains(where: { $0.pid == pid }) {
            // The app quit (or closed its last window). Forget windows that had been closed long before that
            closed.removeAll { record in
                record.pid == pid && record.closedAt.map { date.timeIntervalSince($0) > Self.quitDuration } == true
            }
        }
    }
}
