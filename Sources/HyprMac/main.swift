import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let wm = WindowManager()
    private let switcher = Switcher()
    private let wsSwitcher = WorkspaceSwitcher()
    private let renamePanel = RenamePanel()
    private let shortcutStore = ShortcutStore()
    private lazy var shortcutsWindow = ShortcutsWindow(store: shortcutStore)
    private lazy var hotkeys = HotkeyTap(
        wm: wm, switcher: switcher, wsSwitcher: wsSwitcher, shortcuts: shortcutStore,
        onRename: { [weak self] in self?.renameWorkspace() },
        onShortcut: { [weak self] in self?.wm.launch($0) }
    )
    private var statusItem: NSStatusItem!
    private var started = false
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        wm.onChange = { [weak self] in self?.updateStatusTitle() }

        installSignalHandlers()
        LaunchAtLogin.sync()

        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(opts) {
            startManaging()
        } else {
            updateStatusTitle()
            // Wait for the user to grant Accessibility in System Settings.
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() { t.invalidate(); self?.startManaging() }
            }
        }
    }

    private func startManaging() {
        guard !started else { return }
        started = true
        wm.start()
        if !hotkeys.start() { NSLog("HyprMac: failed to create event tap") }
        hideDock()
        updateStatusTitle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeys.stop()
        DockHider.restore()
        wm.showAll()
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signalSources.append(src)
        }
    }

    // MARK: - Menu bar

    private func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        guard started else { button.title = "⚠︎ Hypr"; return }
        let s = NSAttributedString(string: wm.currentName, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        ])
        if button.attributedTitle != s { button.attributedTitle = s }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !started {
            menu.addItem(withTitle: "Grant Accessibility access to start…", action: #selector(openAccessibility), keyEquivalent: "").target = self
        } else {
            for (i, ws) in wm.workspaces.enumerated() {
                let names = ws.windows.compactMap { wm.windows[$0]?.appName }
                let summary = names.isEmpty ? "empty" : Array(NSOrderedSet(array: names)).compactMap { $0 as? String }.joined(separator: ", ")
                let item = NSMenuItem(title: "\(wm.name(of: ws)) — \(summary)", action: #selector(selectWorkspace(_:)), keyEquivalent: "")
                item.tag = i
                item.target = self
                item.state = i == wm.currentIndex ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Rename current workspace…", action: #selector(renameFromMenu), keyEquivalent: "").target = self
            menu.addItem(withTitle: "App Shortcuts…", action: #selector(openShortcuts), keyEquivalent: "").target = self
            let follow = NSMenuItem(title: "Follow focus to other workspaces", action: #selector(toggleFollow), keyEquivalent: "")
            follow.target = self
            follow.state = wm.followFocus ? .on : .off
            menu.addItem(follow)
            let dock = NSMenuItem(title: "Hide Dock while HyprMac runs", action: #selector(toggleDock), keyEquivalent: "")
            dock.target = self
            dock.state = DockHider.enabled ? .on : .off
            menu.addItem(dock)
            let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            login.target = self
            login.state = LaunchAtLogin.enabled ? .on : .off
            menu.addItem(login)
            menu.addItem(.separator())
            for line in ["⌘Tab  Switch window", "⌥Tab  Switch workspace (recent order, hold ⌥)", "⌥,  Rename workspace", "⌥L / ⌥H  Step through recent workspaces", "⌥⇧L / ⌥⇧H  Move window to a recent workspace", "⌥N  New empty workspace", "⌥⇧N  New workspace with focused window"] {
                let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit HyprMac (restores all windows)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func selectWorkspace(_ sender: NSMenuItem) { wm.switchTo(index: sender.tag) }
    private func renameWorkspace() {
        guard started, !renamePanel.isOpen else { return }
        renamePanel.show(currentName: wm.currentName) { [weak self] newName, refocus in
            guard let self else { return }
            if let newName { self.wm.renameCurrent(newName) }
            if refocus { self.wm.refocusCurrent() }
        }
    }

    @objc private func renameFromMenu() { renameWorkspace() }
    @objc private func openShortcuts() { shortcutsWindow.show() }
    @objc private func toggleFollow() { wm.followFocus.toggle() }

    @objc private func toggleLaunchAtLogin() { LaunchAtLogin.enabled.toggle() }

    @objc private func toggleDock() {
        DockHider.enabled.toggle()
        if DockHider.enabled { hideDock() } else { DockHider.restore(afterRestart: Self.keepNativeSwitcherOff) }
    }

    private func hideDock() {
        DockHider.apply(afterRestart: Self.keepNativeSwitcherOff)
    }

    /// Restarting the Dock can bring back the system ⌘Tab switcher; turn it off again.
    private static func keepNativeSwitcherOff() {
        SymbolicHotKey.setNativeCommandTab(enabled: false)
    }
    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
