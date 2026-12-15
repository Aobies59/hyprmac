import AppKit

/// The Cmd+Tab overlay: one tile per window of the current workspace, MRU order.
final class Switcher {
    private var items: [ManagedWindow] = []
    private var index = 0
    private var panel: NSPanel?
    private var pendingShow: DispatchWorkItem?

    private let cellWidth: CGFloat = 116
    private let cellHeight: CGFloat = 124
    private let padding: CGFloat = 16

    var isActive: Bool { !items.isEmpty }

    func begin(windows: [ManagedWindow], reverse: Bool) {
        guard !windows.isEmpty else { return }
        items = windows
        index = windows.count == 1 ? 0 : (reverse ? windows.count - 1 : 1)
        // Like macOS: a quick Cmd+Tab tap switches without flashing the overlay.
        let work = DispatchWorkItem { [weak self] in self?.render() }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func step(_ delta: Int) {
        guard isActive else { return }
        let n = items.count
        index = ((index + delta) % n + n) % n
        pendingShow?.cancel()
        render()
    }

    func commit() -> ManagedWindow? {
        guard isActive else { return nil }
        let w = items[index]
        end()
        return w
    }

    func cancel() { end() }

    private func end() {
        pendingShow?.cancel()
        pendingShow = nil
        items = []
        panel?.orderOut(nil)
    }

    // MARK: - Drawing

    private func render() {
        guard isActive else { return }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let maxCols = max(1, Int((screen.visibleFrame.width - 2 * padding - 80) / cellWidth))
        let cols = min(items.count, maxCols)
        let rows = Int(ceil(Double(items.count) / Double(cols)))
        let size = NSSize(width: CGFloat(cols) * cellWidth + 2 * padding,
                          height: CGFloat(rows) * cellHeight + 2 * padding)

        let panel = self.panel ?? makePanel()
        self.panel = panel

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 18
        bg.layer?.masksToBounds = true

        for (i, w) in items.enumerated() {
            let col = i % cols, row = i / cols
            let frame = NSRect(x: padding + CGFloat(col) * cellWidth,
                               y: size.height - padding - CGFloat(row + 1) * cellHeight,
                               width: cellWidth, height: cellHeight)
            bg.addSubview(cell(for: w, selected: i == index, frame: frame))
        }

        panel.contentView = bg
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    private func cell(for w: ManagedWindow, selected: Bool, frame: NSRect) -> NSView {
        let v = NSView(frame: frame.insetBy(dx: 4, dy: 4))
        v.wantsLayer = true
        v.layer?.cornerRadius = 12
        if selected {
            v.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            v.shadow = NSShadow()
            v.layer?.shadowColor = NSColor.black.cgColor
            v.layer?.shadowOpacity = 0.35
            v.layer?.shadowRadius = 4
            v.layer?.shadowOffset = CGSize(width: 0, height: -1)
        }

        let icon = NSImageView(frame: NSRect(x: (v.bounds.width - 64) / 2, y: v.bounds.height - 74, width: 64, height: 64))
        icon.image = w.app?.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        v.addSubview(icon)

        let title = w.title.isEmpty ? w.appName : w.title
        let label = NSTextField(labelWithString: title)
        label.frame = NSRect(x: 6, y: 6, width: v.bounds.width - 12, height: 34)
        label.font = .systemFont(ofSize: 11, weight: selected ? .semibold : .regular)
        label.textColor = selected ? .white : .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 2
        label.cell?.truncatesLastVisibleLine = true
        label.toolTip = "\(w.appName) — \(w.title)"
        v.addSubview(label)
        return v
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        return p
    }
}
