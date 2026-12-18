import AppKit
import ApplicationServices

final class ManagedWindow {
    let id: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    let bundleID: String?
    /// Where the window was before we parked it off-screen. Non-nil means "hidden by us".
    var savedPosition: CGPoint?
    var hiddenWhileMinimized = false

    init(id: CGWindowID, pid: pid_t, element: AXUIElement) {
        self.id = id
        self.pid = pid
        self.element = element
        self.bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
    /// The app the user sees: for a helper process (Steam Helper) its parent app (Steam).
    var displayApp: NSRunningApplication? { app.flatMap { ownerApp(of: $0) } ?? app }
    var title: String { AX.string(element, kAXTitleAttribute) ?? "" }
    var appName: String { displayApp?.localizedName ?? "" }
    var isMinimized: Bool { AX.bool(element, kAXMinimizedAttribute) ?? false }
    var document: String? { AX.string(element, kAXDocumentAttribute) }
}

/// Apps whose windows HyprMac manages: regular apps (in the Dock), plus helper processes that
/// draw a regular app's main window. Steam's window, for example, belongs to "Steam Helper",
/// a background-only process whose bundle ID extends Steam's. Other background apps (menu-bar
/// utilities such as BetterTouchTool) stay out.
func isManagedApp(_ app: NSRunningApplication) -> Bool {
    if app.activationPolicy == .regular { return true }
    return app.activationPolicy == .accessory && ownerApp(of: app) != nil
}

/// For a helper process, the running regular app it belongs to (bundle ID "<parent>.something").
func ownerApp(of app: NSRunningApplication) -> NSRunningApplication? {
    guard app.activationPolicy != .regular, let id = app.bundleIdentifier else { return nil }
    return NSWorkspace.shared.runningApplications.first {
        $0.activationPolicy == .regular && $0.processIdentifier != app.processIdentifier
            && ($0.bundleIdentifier.map { id.hasPrefix($0 + ".") } ?? false)
    }
}

final class Workspace {
    var windows: [CGWindowID] = []
    /// User-given name; nil means "use the position number".
    var name: String?

    init(name: String? = nil) { self.name = name }
}

/// Hyprland-style workspaces on top of a single macOS Space.
///
/// Windows that are not in the active workspace are parked in the bottom-right
/// corner of the screen (the same trick AeroSpace uses): it is instant, needs no
/// SIP changes and does not fight with macOS Spaces.
final class WindowManager {
    var workspaces: [Workspace] = [Workspace()]
    var currentIndex = 0
    private(set) var windows: [CGWindowID: ManagedWindow] = [:]
    /// Most-recently-focused first.
    private var mru: [CGWindowID] = []
    /// True while the Mac sleeps, the displays are off or the screen is locked (see `start`).
    private var windowServerUnreliable = false
    /// No window is dropped before this time (set after waking, unlocking or a display change).
    private var holdRemovalsUntil = Date.distantPast
    /// Fullscreen games HyprMac hid in order to switch away from them (see `focus`).
    private var hiddenGames: Set<pid_t> = []
    /// Workspaces, most recently visited first.
    private var wsRecency: [Workspace] = []

    private var observers: [pid_t: AXObserver] = [:]
    var suppressFollowUntil = Date.distantPast
    private var timer: Timer?

    // Session restore (see Session.swift)
    /// When non-nil, refresh() collects new windows here instead of placing them.
    var collectNew: [ManagedWindow]?
    /// Saved windows not found yet, with the workspace they belong to.
    var pending: [PendingWindow] = []
    /// Late-arriving windows are matched against `pending` until this moment.
    var restoreDeadline = Date.distantPast
    var lastSavedSession: Data?
    var saveScheduled = false

    var onChange: (() -> Void)?

    var followFocus: Bool {
        get { UserDefaults.standard.object(forKey: "followFocus") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "followFocus") }
    }

    var current: Workspace { workspaces[currentIndex] }

    // MARK: - Lifecycle

    func start() {
        recoverFromCrash()
        restoreSession()
        if let front = NSWorkspace.shared.frontmostApplication, let id = focusedWindowID(of: front.processIdentifier) {
            touch(id)
        }
        for app in NSWorkspace.shared.runningApplications { observe(app) }

        let nc = NSWorkspace.shared.notificationCenter
        // While the Mac sleeps (including short maintenance wakes with the lid closed), the
        // displays are off or the screen is locked, the window server can report every window as
        // missing or not drawn. Never decide that windows are closed then, nor for a few seconds
        // after things come back, or whole workspaces get dropped.
        let pause: (Notification) -> Void = { [weak self] _ in self?.windowServerUnreliable = true }
        let resume: (Notification) -> Void = { [weak self] _ in
            self?.windowServerUnreliable = false
            self?.holdRemovalsUntil = Date().addingTimeInterval(5)
        }
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                  NSWorkspace.sessionDidResignActiveNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main, using: pause)
        }
        for n in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                  NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main, using: resume)
        }
        // Before a restart, shutdown or logout, put every window back on screen while apps are
        // still running: apps such as Safari save their windows' positions as they quit and
        // reopen them there, so a hidden window would come back off-screen. If the restart is
        // cancelled, hide the other workspaces again.
        nc.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.showAll()
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                guard let self else { return }
                self.activate(self.current, force: true)
            }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: pause)
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: resume)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.holdRemovalsUntil = Date().addingTimeInterval(5)
        }
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // AX is usually not ready the instant an app launches.
            for delay in [0.5, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    self?.observe(app)
                    self?.refresh()
                }
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.observers[app.processIdentifier] = nil
            for w in self.windows.values where w.pid == app.processIdentifier { self.forget(w.id) }
            self.pruneEmpty()
            self.changed()
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.focusChanged(pid: app.processIdentifier)
        }

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
    }

    /// Puts every window back on screen. Called on quit.
    func showAll() {
        saveSession()
        for w in windows.values { show(w) }
        try? FileManager.default.removeItem(at: Self.stateURL)
    }

    // MARK: - Public actions

    func name(of ws: Workspace) -> String {
        if let n = ws.name { return n }
        return String((workspaces.firstIndex { $0 === ws } ?? 0) + 1)
    }

    var currentName: String { name(of: current) }

    /// An empty or whitespace-only name resets to the default number.
    func renameCurrent(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        current.name = trimmed.isEmpty ? nil : trimmed
        changed()
    }

    func switchTo(_ ws: Workspace) { activate(ws) }

    /// Gives focus back to the current workspace (e.g. after the rename popup closes).
    func refocusCurrent() {
        if let id = mru.first(where: { current.windows.contains($0) }) ?? current.windows.first, let w = windows[id] {
            focus(w)
        }
    }

    /// Workspaces most-recently-visited first (the current one is always first).
    func workspacesByRecency() -> [Workspace] {
        let recent = wsRecency.filter { ws in workspaces.contains { $0 === ws } && ws !== current }
        let rest = workspaces.filter { ws in ws !== current && !recent.contains { $0 === ws } }
        return [current] + recent + rest
    }

    /// The focused window, if it belongs to the active workspace.
    func focusedWindowInCurrent() -> CGWindowID? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let id = focusedWindowID(of: front.processIdentifier),
              current.windows.contains(id) else { return nil }
        return id
    }

    /// ⌥⇧L / ⌥⇧H: carry a window to another workspace and follow it there.
    func moveWindow(_ id: CGWindowID, to target: Workspace) {
        guard target !== current, current.windows.contains(id),
              workspaces.contains(where: { $0 === target }) else { return }
        current.windows.removeAll { $0 == id }
        target.windows.append(id)
        touch(id)
        activate(target)  // the old workspace is deleted here if the move left it empty
    }

    func switchTo(index: Int) {
        guard workspaces.indices.contains(index) else { return }
        activate(workspaces[index])
    }

    /// Opt+N / Opt+Shift+N
    func newWorkspace(takingFocusedWindow: Bool) {
        refresh()
        var moving: CGWindowID?
        if takingFocusedWindow,
           let front = NSWorkspace.shared.frontmostApplication,
           let id = focusedWindowID(of: front.processIdentifier),
           current.windows.contains(id) {
            moving = id
        }
        // A new empty workspace while the current one is already empty is pointless.
        if moving == nil && current.windows.isEmpty { return }

        let ws = Workspace()
        workspaces.insert(ws, at: currentIndex + 1)
        if let id = moving {
            current.windows.removeAll { $0 == id }
            ws.windows.append(id)
            touch(id)
        }
        activate(ws, force: true)
    }

    /// Windows of the active workspace, most recently used first (for Cmd+Tab).
    func windowsForSwitcher() -> [ManagedWindow] {
        refresh()
        let ids = current.windows
        let ordered = mru.filter { ids.contains($0) } + ids.filter { !mru.contains($0) }
        return ordered.compactMap { windows[$0] }
    }

    func focus(_ w: ManagedWindow) {
        // A fullscreen game that has taken over the display won't give up the front: macOS keeps
        // it on top whatever we focus. Hide it (it keeps running, and stays in its workspace);
        // focusing its window later unhides it.
        if let game = capturingFrontApp(), game.processIdentifier != w.pid {
            hiddenGames.insert(game.processIdentifier)
            game.hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier != w.pid else { return }
                FrontProcess.focus(pid: w.pid, window: w.id)
            }
        }
        hiddenGames.remove(w.pid)
        for app in [w.app, w.displayApp].compactMap({ $0 }) where app.isHidden { app.unhide() }
        if w.isMinimized { AX.set(w.element, kAXMinimizedAttribute, false) }
        rescueIfStranded(w)
        let appEl = AXUIElementCreateApplication(w.pid)
        AX.set(appEl, kAXFrontmostAttribute, true)
        AX.set(w.element, kAXMainAttribute, true)
        AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        // Ask the window server directly; plain activation is refused while a fullscreen game
        // holds the front. Fall back to normal activation if that isn't available.
        if !FrontProcess.focus(pid: w.pid, window: w.id) { w.app?.activate(options: []) }
        touch(w.id)
    }

    // MARK: - Core

    func activate(_ target: Workspace, force: Bool = false) {
        guard force || target !== current, let idx = workspaces.firstIndex(where: { $0 === target }) else { return }
        suppressFollowUntil = Date().addingTimeInterval(0.5)

        for id in target.windows { if let w = windows[id] { show(w) } }
        for ws in workspaces where ws !== target {
            for id in ws.windows { if let w = windows[id] { hide(w) } }
        }
        currentIndex = idx
        wsRecency.removeAll { $0 === target }
        wsRecency.insert(target, at: 0)
        pruneEmpty()
        persist()

        if let id = mru.first(where: { target.windows.contains($0) }) ?? target.windows.first, let w = windows[id] {
            focus(w)
        } else {
            // Empty workspace: take focus ourselves so keystrokes don't land in a hidden window.
            NSApp.activate(ignoringOtherApps: true)
        }
        changed()
    }

    /// Invariant: only the active workspace may be empty.
    private func pruneEmpty() {
        let cur = current
        workspaces.removeAll { $0 !== cur && $0.windows.isEmpty }
        wsRecency.removeAll { ws in !workspaces.contains { $0 === ws } }
        currentIndex = workspaces.firstIndex { $0 === cur } ?? 0
    }

    func hide(_ w: ManagedWindow) {
        guard w.savedPosition == nil, !w.hiddenWhileMinimized else { return }
        // A display-capturing game can't be moved off-screen; hide the game instead.
        if Self.isCaptureWindow(w.id), let app = w.app {
            hiddenGames.insert(w.pid)
            app.hide()
            return
        }
        // Native fullscreen windows live in their own Space and can't be moved.
        if AX.bool(w.element, "AXFullScreen") == true { return }
        if w.isMinimized {
            w.hiddenWhileMinimized = true
            return
        }
        guard let pos = AX.position(w.element) else { return }
        w.savedPosition = pos
        let park = Self.parkingPoint()
        AX.setPosition(w.element, park)
        // Some apps ignore the first move while busy; check and try once more.
        if let now = AX.position(w.element), abs(now.x - park.x) > 100 {
            AX.setPosition(w.element, park)
        }
    }

    /// Moves a window back onto a display if almost none of it is visible. A window can be left
    /// at the hiding spot by an app that restores its windows' last positions after a restart
    /// (Safari does), or by anything else that moved it while HyprMac had it hidden.
    func rescueIfStranded(_ w: ManagedWindow) {
        guard w.savedPosition == nil, AX.bool(w.element, "AXFullScreen") != true,
              let pos = AX.position(w.element), let size = AX.size(w.element),
              size.width > 0, size.height > 0 else { return }
        let frame = CGRect(origin: pos, size: size)
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let displays = ids.map { CGDisplayBounds($0) }
        guard !displays.isEmpty else { return }
        let visible = displays.reduce(0.0) { sum, d in
            let i = d.intersection(frame)
            return sum + (i.isNull ? 0 : i.width * i.height)
        }
        // Visible enough if at least a 100×100 area (or 10% of the window) is on a display.
        guard visible < min(10_000, frame.width * frame.height * 0.1) else { return }
        let main = CGDisplayBounds(CGMainDisplayID())
        let menuBar: CGFloat = 30
        let x = main.minX + max(0, (main.width - size.width) / 2)
        let y = main.minY + menuBar + max(0, (main.height - menuBar - size.height) / 2)
        AX.setPosition(w.element, CGPoint(x: x, y: y))
    }

    private func show(_ w: ManagedWindow) {
        w.hiddenWhileMinimized = false
        if hiddenGames.remove(w.pid) != nil { w.app?.unhide() }
        guard let pos = w.savedPosition else { return }
        AX.setPosition(w.element, pos)
        w.savedPosition = nil
        rescueIfStranded(w)  // e.g. the saved spot was on a display that's gone now
    }

    /// Bottom-right corner of the right-most display (in AX / top-left coordinates).
    private static func parkingPoint() -> CGPoint {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let rect = ids.map { CGDisplayBounds($0) }.max { $0.maxX < $1.maxX } ?? CGDisplayBounds(CGMainDisplayID())
        return CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)
    }

    // MARK: - Window discovery

    func refresh() {
        let me = getpid()
        let candidates = Self.normalWindowIDs()
        // A window is "real" if it sits on some Space (the current one, another desktop, or a
        // fullscreen app's Space). Ordered-out windows, like the invisible ones that background
        // apps such as BetterTouchTool keep around, are on no Space at all.
        //
        // Some apps (Beeper and other Electron apps) "close" a window with ⌘W by ordering it out:
        // it then still belongs to the visible Space but isn't drawn. So a window counts as shown
        // if it is drawn on screen, or if it lives only on Spaces that aren't visible right now
        // (another desktop, a fullscreen app's Space).
        let visibleSpaces = Spaces.visibleSpaces()
        let isShown: (CGWindowID) -> Bool = { id in
            guard let onScreen = candidates[id] else { return false }
            if onScreen { return true }
            let spaces = Spaces.spaces(of: id)
            return !spaces.isEmpty && spaces.isDisjoint(with: visibleSpaces)
        }

        // 1. Adopt new windows. AX only lists windows on the *current* Space, so this pass can
        //    discover windows but must never be used to decide that a window is gone.
        for app in NSWorkspace.shared.runningApplications
        where isManagedApp(app) && app.processIdentifier != me && !app.isHidden {
            let pid = app.processIdentifier
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.25)
            for el in AX.windows(ofApp: appEl) ?? [] {
                guard let id = AX.windowID(el), windows[id] == nil else { continue }
                guard isShown(id) || AX.bool(el, kAXMinimizedAttribute) == true, AX.isManageable(el) else { continue }
                let w = ManagedWindow(id: id, pid: pid, element: el)
                rescueIfStranded(w)
                windows[id] = w
                if collectNew != nil { collectNew!.append(w) } else { place(w) }
            }
        }

        // 2. Drop windows that are really gone, asking the window server (which sees all Spaces).
        //    Skip this while its answers can't be trusted (asleep, locked, no display, or an
        //    empty list), or every window would look closed.
        var activeDisplays: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &activeDisplays)
        guard !windowServerUnreliable, Date() >= holdRemovalsUntil, activeDisplays > 0, !candidates.isEmpty else {
            changed()
            return
        }
        var removed = false
        hiddenGames = hiddenGames.filter { NSRunningApplication(processIdentifier: $0) != nil }
        for w in Array(windows.values) {
            let alive: Bool
            if candidates[w.id] == nil {
                alive = false  // closed (or the app quit)
            } else if hiddenGames.contains(w.pid) {
                alive = true  // a fullscreen game HyprMac hid to switch away; it keeps its workspace
            } else if w.app?.isHidden == true || w.displayApp?.isHidden == true {
                // A hidden app's windows leave their workspace. Some apps (Beeper, Discord and other
                // Electron apps) hide themselves on ⌘W, which looks exactly like ⌘H. When the app
                // comes back, its windows are adopted into the current workspace like new ones.
                // Put a parked window back on screen first, or it would reappear off-screen.
                show(w)
                alive = false
            } else if w.savedPosition != nil || w.hiddenWhileMinimized || isShown(w.id) {
                alive = true
            } else {
                alive = w.isMinimized  // otherwise it was ordered out (e.g. a settings window "closed" by hiding it)
            }
            if !alive {
                show(w)  // never leave a dropped window parked off-screen
                forget(w.id)
                removed = true
            }
        }
        if removed { pruneEmpty() }
        changed()
    }

    /// Normal-level, not fully transparent windows on any Space, mapped to "currently drawn on screen".
    /// Window level of a game that has taken over the display; it covers everything else.
    static let captureLevel = Int(CGShieldingWindowLevel())

    /// True if the window is drawn at display-capture level (a fullscreen game).
    static func isCaptureWindow(_ id: CGWindowID) -> Bool {
        guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let layer = info.first?[kCGWindowLayer as String] as? Int else { return false }
        return layer >= captureLevel
    }

    /// The frontmost app, if it is a game covering the display with a capture-level window.
    private func capturingFrontApp() -> NSRunningApplication? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let captures = info.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == front.processIdentifier
                && (($0[kCGWindowLayer as String] as? Int) ?? 0) >= Self.captureLevel
        }
        return captures ? front : nil
    }

    private static func normalWindowIDs() -> [CGWindowID: Bool] {
        guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [:] }
        var ids: [CGWindowID: Bool] = [:]
        for w in info {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0 || layer >= Self.captureLevel,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let id = w[kCGWindowNumber as String] as? Int else { continue }
            ids[CGWindowID(id)] = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
        }
        return ids
    }

    func forget(_ id: CGWindowID) {
        windows[id] = nil
        mru.removeAll { $0 == id }
        for ws in workspaces { ws.windows.removeAll { $0 == id } }
    }

    private func touch(_ id: CGWindowID) {
        mru.removeAll { $0 == id }
        mru.insert(id, at: 0)
    }

    func focusedWindowID(of pid: pid_t) -> CGWindowID? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        guard let win = AX.element(appEl, kAXFocusedWindowAttribute) else { return nil }
        return AX.windowID(win)
    }

    private func workspace(of id: CGWindowID) -> Workspace? {
        workspaces.first { $0.windows.contains(id) }
    }

    // MARK: - Focus tracking

    fileprivate func focusChanged(pid: pid_t) {
        guard pid != getpid() else { return }
        guard let id = focusedWindowID(of: pid) else { return }
        if windows[id] == nil { refresh() }
        guard windows[id] != nil else { return }
        touch(id)

        // Something outside our control focused a window in another workspace
        // (Dock click, notification, `open` command...): follow it there.
        if Date() > suppressFollowUntil, followFocus,
           let ws = workspace(of: id), ws !== current {
            activate(ws)
        }
    }

    fileprivate func windowCreated() {
        refresh()
    }

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard isManagedApp(app), pid != getpid(), observers[pid] == nil else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, axCallback, &observer) == .success, let observer else { return }
        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var ok = false
        for n in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
            if AXObserverAddNotification(observer, appEl, n as CFString, refcon) == .success { ok = true }
        }
        guard ok else { return }  // app not ready yet; we'll retry on the next launch callback
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    func changed() {
        onChange?()
        scheduleSave()
    }

    // MARK: - Crash safety

    private static var stateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HyprMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("hidden-windows.json")
    }

    /// Remembers where hidden windows belong, so a crash never strands them off-screen.
    /// When the Mac last booted. Window ids start over after a reboot, so hidden-window data
    /// from an earlier boot points at the wrong windows.
    private static var bootTime: Int {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &tv, &size, nil, 0)
        return tv.tv_sec
    }

    private func persist() {
        var dict: [String: [Double]] = [:]
        for w in windows.values {
            if let p = w.savedPosition { dict[String(w.id)] = [p.x, p.y] }
        }
        let state: [String: Any] = ["boot": Self.bootTime, "windows": dict]
        if let data = try? JSONSerialization.data(withJSONObject: state) {
            try? data.write(to: Self.stateURL)
        }
    }

    private func recoverFromCrash() {
        defer { try? FileManager.default.removeItem(at: Self.stateURL) }
        guard let data = try? Data(contentsOf: Self.stateURL),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              state["boot"] as? Int == Self.bootTime,  // from an earlier boot: ids mean other windows now
              let dict = state["windows"] as? [String: [Double]], !dict.isEmpty else { return }
        for app in NSWorkspace.shared.runningApplications where isManagedApp(app) {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appEl, 0.25)
            for el in AX.windows(ofApp: appEl) ?? [] {
                if let id = AX.windowID(el), let p = dict[String(id)], p.count == 2 {
                    AX.setPosition(el, CGPoint(x: p[0], y: p[1]))
                }
            }
        }
    }
}

// MARK: - App shortcuts

extension WindowManager {
    /// Runs a user app shortcut. Plain: open/activate the app like the Dock does.
    /// "New window / relaunch": use the app's "New Window" menu item if it has one, otherwise close
    /// its windows and reopen it (the process keeps running); either way the window lands here.
    func launch(_ shortcut: AppShortcut) {
        let url = shortcut.appURL
        let running = NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path
        }
        guard shortcut.forceNew, let running else {
            openApp(url)
            return
        }
        let pid = running.processIdentifier
        let before = Set(windows.values.filter { $0.pid == pid }.map(\.id))

        switch pressNewWindowMenuItem(pid: pid) {
        case .pressed:
            suppressFollowUntil = Date().addingTimeInterval(1.5)
            focusNewWindow(of: pid, excluding: before)
            return
        case .menuUnreadable:
            // The app didn't answer (busy, or just after waking). Closing its windows on a guess
            // could destroy work, so just bring the app forward.
            openApp(url)
            return
        case .noItem:
            break
        }

        // No "New Window": close every window of the app and reopen it in this workspace.
        for w in windows.values where w.pid == pid {
            show(w)          // put parked windows back first so nothing is stranded off-screen
            forget(w.id)     // so the reopened window is adopted into the current workspace
            if let close = AX.element(w.element, kAXCloseButtonAttribute) { _ = AX.press(close) }
        }
        pruneEmpty()
        persist()
        changed()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.suppressFollowUntil = Date().addingTimeInterval(1.5)
            self.openApp(url)
            self.focusNewWindow(of: pid, excluding: [])
        }
    }

    private func openApp(_ url: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    /// Waits (up to ~2s) for a new window of `pid` to show up in this workspace, then focuses it.
    private func focusNewWindow(of pid: pid_t, excluding before: Set<CGWindowID>, attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.refresh()
            if let id = self.current.windows.last(where: { self.windows[$0]?.pid == pid && !before.contains($0) }),
               let w = self.windows[id] {
                self.focus(w)
            } else if attempt < 8 {
                self.focusNewWindow(of: pid, excluding: before, attempt: attempt + 1)
            }
        }
    }

    /// Presses the app's "New Window" menu item (or its translation) if it has one.
    /// Exact "New Window…" titles win; otherwise any item naming both "new" and "window", such as
    /// Finder's "New Finder Window". Private / incognito windows are only used as a last resort.
    private enum NewWindowResult { case pressed, noItem, menuUnreadable }

    private func pressNewWindowMenuItem(pid: pid_t) -> NewWindowResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let bar = AX.element(app, kAXMenuBarAttribute) else { return .menuUnreadable }
        let menus = AX.children(bar)
        guard !menus.isEmpty else { return .menuUnreadable }
        // (word for "new", word for "window") per language; the exact phrase is "new window" order.
        let pairs: [(String, String)] = [
            ("new", "window"), ("nueva", "ventana"), ("nuevo", "ventana"), ("nouvelle", "fenêtre"),
            ("neues", "fenster"), ("neue", "fenster"), ("nuova", "finestra"), ("nova", "janela"),
            ("nieuw", "venster"), ("nowe", "okno"), ("ny", "vindu"), ("nytt", "fönster"),
            ("nyt", "vindue"), ("uusi", "ikkuna"),
        ]
        let avoid = ["private", "privada", "privée", "privates", "privata", "incognito", "incógnito"]

        func score(_ raw: String) -> Int {
            let t = raw.lowercased()
            let words = t.split(whereSeparator: { !$0.isLetter }).map(String.init)
            for (n, w) in pairs {
                if t.hasPrefix("\(n) \(w)") && !avoid.contains(where: t.contains) { return 3 }
            }
            for (n, w) in pairs where words.contains(n) && words.contains(where: { $0.hasPrefix(w) }) {
                return avoid.contains(where: t.contains) ? 1 : 2
            }
            return 0
        }

        var best: (score: Int, item: AXUIElement)?
        for top in menus {
            for menu in AX.children(top) {
                for item in AX.children(menu) {
                    guard let t = AX.string(item, kAXTitleAttribute), !t.isEmpty,
                          AX.bool(item, kAXEnabledAttribute) != false,
                          AX.children(item).isEmpty else { continue }  // skip submenus
                    let s = score(t)
                    if s > (best?.score ?? 0) { best = (s, item) }
                    if s == 3 { return AX.press(item) ? .pressed : .menuUnreadable }
                }
            }
        }
        if let best { return AX.press(best.item) ? .pressed : .menuUnreadable }
        return .noItem
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let wm = Unmanaged<WindowManager>.fromOpaque(refcon).takeUnretainedValue()
    switch notification as String {
    case kAXWindowCreatedNotification:
        wm.windowCreated()
    case kAXFocusedWindowChangedNotification:
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if pid == NSWorkspace.shared.frontmostApplication?.processIdentifier {
            wm.focusChanged(pid: pid)
        }
    default:
        break
    }
}
