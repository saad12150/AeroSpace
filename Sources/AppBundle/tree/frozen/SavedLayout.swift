import AppKit
import Common

/// The layout on the disk. It survives restarts of AeroSpace, of other apps, and of the computer
struct SavedLayout: Codable, Equatable, Sendable {
    let bootId: String
    var savedAt: Date
    let world: FrozenWorld
    /// Positions of floating windows that are hidden in the corner of the screen. If AeroSpace crashes, the windows stay
    /// in the corner, and it's the only way to find out where they were. See: MacWindow.hideInCorner
    let hiddenPositions: [UInt32: CGPoint]
    let memory: WindowMemory

    static func read(from file: URL) -> SavedLayout? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedLayout.self, from: $0) }
    }

    func write(to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700], // The file contains window titles
        )
        try JSONEncoder.aeroSpaceDefault.encode(self).write(to: file, options: .atomic)
    }

    /// The same pid during the same boot guarantees that it's the same window, and not another window that reuses the id
    func worldToRestore(bootId: String, pidOfWindow: (UInt32) -> Int32?) -> FrozenWorld? {
        let result = world.keepingWindows { id in
            pidOfWindow(id).flatMap { workspaceOfWindow(id, pid: $0, bootId: bootId) } != nil
        }
        return result.windowIds.isEmpty ? nil : result
    }

    func workspaceOfWindow(_ windowId: UInt32, pid: Int32, bootId: String) -> String? {
        if bootId != self.bootId { return nil }
        return memory.open.first { $0.windowId == windowId && $0.pid == pid }?.workspace
    }
}

@MainActor private let savedLayoutFile: URL = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Application Support/\(aeroSpaceAppId)/layout.json")
@MainActor private let saveDelay: Duration = .seconds(1)

@MainActor private var memory = WindowMemory()
/// Not nil only until the layout is restored at startup
@MainActor private var layoutToRestore: SavedLayout? = nil
@MainActor private(set) var isLayoutRestoredAtStartup = false
/// For windows of slow apps that are detected after the layout is restored
@MainActor private var layoutForLateWindows: (layout: SavedLayout, deadline: Date)? = nil
@MainActor private var lastSavedLayout: SavedLayout? = nil
/// Saving is disabled during startup. Otherwise, the good layout would be overridden before it's restored
@MainActor private var isSavingEnabled = false
@MainActor private var saveTask: Task<(), Never>? = nil

@MainActor func loadSavedLayout() {
    if serverArgs.isReadOnly { return }
    guard let layout = SavedLayout.read(from: savedLayoutFile) else { return }
    layoutToRestore = layout
    memory = layout.memory.restored(
        savedAt: layout.savedAt,
        isSameBoot: layout.bootId == currentBootId,
        isAppRunning: isAppRunning,
    )
}

/// Must be called when all windows are already registered
@MainActor func restoreSavedLayoutOnce() async throws {
    guard let layout = layoutToRestore else { return }
    layoutToRestore = nil
    layoutForLateWindows = (layout, deadline: .now + 60)
    guard let world = layout.worldToRestore(bootId: currentBootId, pidOfWindow: { MacWindow.allWindowsMap[$0]?.app.pid })
    else { return }

    try await world.restore()
    isLayoutRestoredAtStartup = true
    for (id, position) in layout.hiddenPositions where world.windowIds.contains(id) {
        guard let window = MacWindow.allWindowsMap[id], window.isFloating else { continue }
        window.hiddenPosition = position
    }

    // Windows were moved to other workspaces. Synchronize the focus
    if let window = try await getNativeFocusedWindow(.cancellable), window.focusWindow() { return }
    _ = mainMonitor.activeWorkspace.focusWorkspace()
}

/// If the app was relaunched, move its window to the workspace where the window was before
@MainActor func moveToRememberedWorkspace(_ window: Window) async {
    if serverArgs.isReadOnly || !(window.parent is TilingContainer) { return } // Skip dialogs and popups
    let pid = window.app.pid
    let bundleId = window.app.rawAppBundleId
    if layoutToRestore?.workspaceOfWindow(window.windowId, pid: pid, bootId: currentBootId) != nil {
        return // restoreSavedLayoutOnce will move the window
    }
    if let (layout, deadline) = layoutForLateWindows {
        if deadline < .now {
            layoutForLateWindows = nil
        } else if let name = layout.workspaceOfWindow(window.windowId, pid: pid, bootId: currentBootId) {
            try? await window.relayoutWindow(on: Workspace.get(byName: name), .nonCancellable, forceTile: true)
            return
        }
    }
    // Launchers and menu bar apps (e.g. Raycast) must appear on the focused workspace
    if window.macAppUnsafe.nsApp.activationPolicy != .regular { return }
    memory.closeWindowsOfTerminatedApps(now: .now, isAppRunning: isAppRunning)

    let title = memory.isTitleNeeded(bundleId: bundleId, pid: pid, now: .now)
        ? try? await window.getTitle(.nonCancellable)
        : nil
    // Check the parent for the second time because of the suspension point above
    guard window.parent is TilingContainer,
          let name = memory.claimWorkspace(bundleId: bundleId, pid: pid, title: title, now: .now)
    else { return }
    let workspace = Workspace.get(byName: name)
    if window.nodeWorkspace == workspace { return }
    try? await window.relayoutWindow(on: workspace, .nonCancellable, forceTile: true)
}

@MainActor func enableLayoutSaving() {
    isSavingEnabled = !serverArgs.isReadOnly
    scheduleLayoutSaving()
}

@MainActor func scheduleLayoutSaving() {
    if !isSavingEnabled || saveTask != nil { return }
    saveTask = Task.startUnstructured { @MainActor in
        try? await Task.sleep(for: saveDelay)
        await saveLayout()
        saveTask = nil
    }
}

@MainActor private func saveLayout() async {
    // When the screen is locked, windows look like they are closed. See: closedWindowsCache
    if !TrayMenuModel.shared.isEnabled || isScreenLocked { return }

    var titles: [UInt32: String] = Dictionary(
        memory.open.compactMap { record in record.title.map { (record.windowId, $0) } },
        uniquingKeysWith: { first, _ in first },
    )
    // Titles are only necessary to distinguish windows of the same app
    for (_, windows) in Workspace.all.flatMap(\.allLeafWindowsRecursive).grouped(by: \.app.pid) where windows.count > 1 {
        for window in windows {
            if let title = try? await window.getTitle(.nonCancellable), !title.isEmpty {
                titles[window.windowId] = title
            }
        }
    }

    // atomic synchronous section
    if isScreenLocked { return }
    let open = Workspace.all.flatMap { workspace in
        workspace.allLeafWindowsRecursive.map {
            WindowRecord(
                windowId: $0.windowId,
                pid: $0.app.pid,
                bundleId: $0.app.rawAppBundleId,
                title: titles[$0.windowId],
                workspace: workspace.name,
            )
        }
    }
    if open.isEmpty { return } // Most probably, accessibility API is temporarily unavailable
    memory.update(open: open, now: .now)
    var layout = SavedLayout(
        bootId: currentBootId,
        savedAt: lastSavedLayout?.savedAt ?? .now,
        world: .current,
        hiddenPositions: Dictionary(
            MacWindow.allWindows.filter(\.isFloating).compactMap { window in window.hiddenPosition.map { (window.windowId, $0) } },
            uniquingKeysWith: { first, _ in first },
        ),
        memory: memory,
    )
    if layout == lastSavedLayout { return }
    layout.savedAt = .now
    do {
        try layout.write(to: savedLayoutFile)
        lastSavedLayout = layout
    } catch {
        eprint("Can't save the layout to \(savedLayoutFile.path): \(error)")
    }
}

@MainActor private func isAppRunning(_ record: WindowRecord) -> Bool {
    guard let app = record.pid.flatMap({ NSRunningApplication(processIdentifier: $0) }) else { return false }
    return !app.isTerminated && app.bundleIdentifier == record.bundleId
}

@MainActor private var isScreenLocked: Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true ||
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId
}

@MainActor private let currentBootId: String = {
    var size = 0
    unsafe sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
    var buffer = [UInt8](repeating: 0, count: size)
    unsafe sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0)
    return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
}()
