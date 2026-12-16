import AppKit

/// A non-activating panel that can still take keyboard focus (like Spotlight). macOS no longer
/// lets a background app activate itself, so a normal window would never get the keystrokes.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The ⌥, popup: a small text field to rename the current workspace.
/// Enter saves, Esc (or clicking away) cancels, an empty name resets to the number.
final class RenamePanel: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private var panel: KeyPanel?
    private var field: NSTextField!
    /// (new name or nil if cancelled, whether focus should go back to the workspace)
    private var onDone: ((String?, Bool) -> Void)?
    /// Only treat "lost focus" as a click-away once the panel actually had focus.
    private var hadFocus = false

    var isOpen: Bool { panel?.isVisible == true }

    func show(currentName: String, onDone: @escaping (String?, Bool) -> Void) {
        guard !isOpen else { return }
        self.onDone = onDone
        hadFocus = false

        let size = NSSize(width: 300, height: 84)
        let panel = self.panel ?? makePanel(size: size)
        self.panel = panel
        field.stringValue = currentName

        let screen = NSScreen.main ?? NSScreen.screens[0]
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2))
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        NSLog("HyprMac: rename popup shown, isKey=\(panel.isKeyWindow)")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        hadFocus = true
    }

    private func makePanel(size: NSSize) -> KeyPanel {
        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = OverlayLevel.level
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = false
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        p.delegate = self

        let bg = Overlay.background(size: size)
        let title = NSTextField(labelWithString: "Rename workspace")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.frame = NSRect(x: 16, y: size.height - 30, width: size.width - 32, height: 16)
        bg.addSubview(title)

        field = NSTextField(frame: NSRect(x: 16, y: 16, width: size.width - 32, height: 28))
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = "Empty = default number"
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        bg.addSubview(field)

        p.contentView = bg
        return p
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finish(field.stringValue, refocus: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finish(nil, refocus: true)
            return true
        default:
            return false
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard hadFocus else { return }
        finish(nil, refocus: false)  // clicked away: leave focus where the user put it
    }

    private func finish(_ value: String?, refocus: Bool) {
        guard let done = onDone else { return }
        onDone = nil
        panel?.orderOut(nil)
        done(value, refocus)
    }
}
