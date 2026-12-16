import AppKit
import CoreGraphics
import Carbon

/// Global keyboard interception through a CGEventTap (needs Accessibility permission).
///
/// Bindings:
///   Cmd+Tab / Cmd+Shift+Tab   window switcher (current workspace only)
///   Opt+Tab / Opt+Shift+Tab   workspace switcher, recent order (hold Opt, release to pick)
///   Opt+,                     rename current workspace
///   Opt+L / Opt+H             same switcher: L steps forward, H backward
///   Opt+Shift+L / Opt+Shift+H same, but carries the focused window to the picked workspace
///   Opt+N                     new empty workspace
///   Opt+Shift+N               new workspace with the focused window
///   Opt+…                     user app shortcuts (App Shortcuts… window)
final class HotkeyTap {
    private enum Key {
        static let tab: Int64 = 48
        static let n: Int64 = 45
        static let h: Int64 = 4
        static let l: Int64 = 37
        static let escape: Int64 = 53
        static let left: Int64 = 123
        static let right: Int64 = 124
        static let returnKey: Int64 = 36
        static let comma: Int64 = 43
        static let up: Int64 = 126
        static let down: Int64 = 125
    }

    private let wm: WindowManager
    private let switcher: Switcher
    private let wsSwitcher: WorkspaceSwitcher
    private let onRename: () -> Void
    private let shortcuts: ShortcutStore
    private let onShortcut: (AppShortcut) -> Void
    private var tap: CFMachPort?

    private enum Session { case none, windows, workspaces }
    /// Tracked synchronously inside the tap callback so a fast modifier release is never missed.
    private var session = Session.none

    init(wm: WindowManager, switcher: Switcher, wsSwitcher: WorkspaceSwitcher, shortcuts: ShortcutStore,
         onRename: @escaping () -> Void, onShortcut: @escaping (AppShortcut) -> Void) {
        self.wm = wm
        self.switcher = switcher
        self.wsSwitcher = wsSwitcher
        self.shortcuts = shortcuts
        self.onRename = onRename
        self.onShortcut = onShortcut
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: tapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        SymbolicHotKey.setNativeCommandTab(enabled: false)
        if DebugLog.enabled {
            DebugLog.log("event tap started, window-server focus available=\(FrontProcess.isAvailable)")
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let tap = self?.tap else { return }
                DebugLog.log("heartbeat: tapEnabled=\(CGEvent.tapIsEnabled(tap: tap)) secureInput=\(IsSecureEventInputEnabled()) front=\(DebugLog.frontmost)")
            }
        }
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        SymbolicHotKey.setNativeCommandTab(enabled: true)
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DebugLog.log("tap disabled (\(type == .tapDisabledByTimeout ? "timeout" : "user input")), re-enabling")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }

        let flags = event.flags
        let cmd = flags.contains(.maskCommand)
        let opt = flags.contains(.maskAlternate)
        let shift = flags.contains(.maskShift)
        let ctrl = flags.contains(.maskControl)

        if type == .flagsChanged {
            if session == .windows && !cmd {
                session = .none
                async { [self] in commitWindow() }
            } else if session == .workspaces && !opt {
                session = .none
                async { [self] in commitWorkspace() }
            }
            return false
        }

        guard type == .keyDown else { return false }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        if key == Key.tab && (cmd || opt) {
            DebugLog.log("tab key: cmd=\(cmd) opt=\(opt) session=\(session) front=\(DebugLog.frontmost)")
        }

        switch session {
        case .windows:
            switch key {
            case Key.tab where cmd: async { [self] in switcher.step(shift ? -1 : 1) }
            case Key.right: async { [self] in switcher.step(1) }
            case Key.left: async { [self] in switcher.step(-1) }
            case Key.escape:
                session = .none
                async { [self] in switcher.cancel() }
            case Key.returnKey:
                session = .none
                async { [self] in commitWindow() }
            default: break
            }
            return true  // swallow everything while the switcher is up
        case .workspaces:
            switch key {
            case Key.tab where opt: async { [self] in wsSwitcher.step(shift ? -1 : 1) }
            case Key.l: async { [self] in wsSwitcher.step(1) }
            case Key.h: async { [self] in wsSwitcher.step(-1) }
            case Key.down: async { [self] in wsSwitcher.step(1) }
            case Key.up: async { [self] in wsSwitcher.step(-1) }
            case Key.escape:
                session = .none
                async { [self] in wsSwitcher.cancel() }
            case Key.returnKey:
                session = .none
                async { [self] in commitWorkspace() }
            default: break
            }
            return true
        case .none:
            break
        }

        if key == Key.tab && cmd && !opt && !ctrl {
            session = .windows
            async { [self] in
                let list = wm.windowsForSwitcher()
                DebugLog.log("window switcher: \(list.map { "\($0.appName)#\($0.id)" })")
                if DebugLog.enabled { DebugLog.log(wm.debugDescribeFront()) }
                switcher.begin(windows: list, reverse: shift)
                // Cmd may have been released before we got here.
                if session != .windows { commitWindow() }
            }
            return true
        }
        let startsWorkspaceSession = (key == Key.tab || key == Key.l || key == Key.h) && opt && !cmd && !ctrl
        if startsWorkspaceSession {
            // Tab and L go to the previous workspace, ⇧Tab and H to the oldest one.
            let reverse = key == Key.h || (key == Key.tab && shift)
            let moving = shift && key != Key.tab  // ⌥⇧L / ⌥⇧H carry the focused window
            session = .workspaces
            async { [self] in
                if moving {
                    guard let id = wm.focusedWindowInCurrent() else { session = .none; return }
                    wsSwitcher.begin(wm: wm, reverse: reverse, moving: id)
                } else {
                    wsSwitcher.begin(wm: wm, reverse: reverse)
                }
                if !wsSwitcher.isActive { session = .none }
                if session != .workspaces { commitWorkspace() }
            }
            return true
        }
        if key == Key.comma && opt && !cmd && !ctrl {
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { async { [self] in onRename() } }
            return true
        }
        if key == Key.n && opt && !cmd && !ctrl {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
            async { [self] in wm.newWorkspace(takingFocusedWindow: shift) }
            return true
        }
        // User-defined app shortcuts (always ⌥ + something).
        if opt, let shortcut = shortcuts.match(keyCode: key, cmd: cmd, shift: shift, ctrl: ctrl) {
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                async { [self] in onShortcut(shortcut) }
            }
            return true
        }
        return false
    }

    private func commitWindow() {
        let w = switcher.commit()
        DebugLog.log("window commit: \(w.map { "\($0.appName)#\($0.id)" } ?? "none")")
        if let w { wm.focus(w) }
        if DebugLog.enabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { DebugLog.log("after commit front=\(DebugLog.frontmost)") }
        }
    }

    private func commitWorkspace() {
        guard let (ws, moving) = wsSwitcher.commit() else { DebugLog.log("workspace commit: none"); return }
        DebugLog.log("workspace commit: \(wm.name(of: ws)) moving=\(moving.map(String.init) ?? "-")")
        if DebugLog.enabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { DebugLog.log("after commit front=\(DebugLog.frontmost)") }
        }
        if let moving { wm.moveWindow(moving, to: ws) } else { wm.switchTo(ws) }
    }

    /// Keep the tap callback fast; do the (possibly slow) AX work right after it returns.
    private func async(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let me = Unmanaged<HotkeyTap>.fromOpaque(refcon).takeUnretainedValue()
    return me.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
}
