import AppKit

/// The ⌥Tab / ⌥L / ⌥H overlay: workspace names, most recently used first (like ⌘Tab).
/// Hold ⌥ and step through it, release to switch. In "move" mode (⌥⇧L / ⌥⇧H) the
/// focused window is carried to the chosen workspace.
final class WorkspaceSwitcher {
    private var items: [(workspace: Workspace, name: String, isCurrent: Bool)] = []
    private var index = 0
    /// Window being carried, in move mode.
    private(set) var movingWindow: CGWindowID?
    private var panel: NSPanel?
    private var pendingShow: DispatchWorkItem?

    private let rowHeight: CGFloat = 34
    private let padding: CGFloat = 10

    var isActive: Bool { !items.isEmpty }

    func begin(wm: WindowManager, reverse: Bool, moving: CGWindowID? = nil) {
        guard wm.workspaces.count > 1 else { return }
        items = wm.workspacesByRecency().map { ws in (ws, wm.name(of: ws), ws === wm.current) }
        movingWindow = moving
        // Current workspace is first; start on the previous one (or the oldest when reversed).
        index = reverse ? items.count - 1 : 1
        // A quick tap jumps straight there without flashing the list.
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

    func commit() -> (workspace: Workspace, moving: CGWindowID?)? {
        guard isActive else { return nil }
        let result = (items[index].workspace, movingWindow)
        end()
        return result
    }

    func cancel() { end() }

    private func end() {
        pendingShow?.cancel()
        pendingShow = nil
        items = []
        movingWindow = nil
        panel?.orderOut(nil)
    }

    private func render() {
        guard isActive else { return }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let font = NSFont.systemFont(ofSize: 15, weight: .medium)
        let boldFont = NSFont.systemFont(ofSize: 15, weight: .bold)
        let textWidth = items.map { ($0.name as NSString).size(withAttributes: [.font: boldFont]).width }.max() ?? 0
        let width = min(max(textWidth + 60, 200), screen.visibleFrame.width * 0.6)
        let header: CGFloat = movingWindow == nil ? 0 : 24
        let height = CGFloat(items.count) * rowHeight + 2 * padding + header
        let size = NSSize(width: width, height: height)

        let panel = self.panel ?? Overlay.makePanel()
        self.panel = panel
        let bg = Overlay.background(size: size)
        if header > 0 {
            let title = NSTextField(labelWithString: "Move window to")
            title.font = .systemFont(ofSize: 11, weight: .semibold)
            title.textColor = .secondaryLabelColor
            title.frame = NSRect(x: padding + 8, y: height - padding - 18, width: width - 2 * padding, height: 14)
            bg.addSubview(title)
        }

        for (i, item) in items.enumerated() {
            let y = height - padding - header - CGFloat(i + 1) * rowHeight
            let row = NSView(frame: NSRect(x: padding, y: y, width: width - 2 * padding, height: rowHeight).insetBy(dx: 0, dy: 2))
            row.wantsLayer = true
            row.layer?.cornerRadius = 8
            let selected = i == index
            if selected {
                row.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                row.shadow = NSShadow()
                row.layer?.shadowColor = NSColor.black.cgColor
                row.layer?.shadowOpacity = 0.35
                row.layer?.shadowRadius = 4
                row.layer?.shadowOffset = CGSize(width: 0, height: -1)
            }

            let dot = NSTextField(labelWithString: item.isCurrent ? "●" : "")
            dot.font = .systemFont(ofSize: 8)
            dot.textColor = selected ? .white : .secondaryLabelColor
            dot.frame = NSRect(x: 8, y: (row.bounds.height - 12) / 2, width: 12, height: 12)
            row.addSubview(dot)

            let label = NSTextField(labelWithString: item.name)
            label.font = selected ? boldFont : font
            label.textColor = selected ? .white : .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: 24, y: (row.bounds.height - 20) / 2, width: row.bounds.width - 32, height: 20)
            row.addSubview(label)
            bg.addSubview(row)
        }

        panel.contentView = bg
        let origin = NSPoint(x: screen.frame.midX - width / 2, y: screen.frame.midY - height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        panel.invalidateShadow()  // shadow follows the rounded mask
    }
}

/// Shared look for the switcher overlays.
enum Overlay {
    static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = OverlayLevel.level
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        return p
    }

    /// Blurred rounded background. The rounding must come from `maskImage`: with behind-window
    /// blending the blur is drawn by the window server for the whole window rectangle, so a layer
    /// corner radius alone leaves a square backdrop showing behind the rounded corners.
    static func background(size: NSSize, radius: CGFloat = 14) -> NSVisualEffectView {
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.maskImage = roundedMask(radius: radius)
        return bg
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
