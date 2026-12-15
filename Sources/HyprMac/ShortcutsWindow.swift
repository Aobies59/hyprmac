import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "App Shortcuts…" settings window.
final class ShortcutsWindow {
    private let store: ShortcutStore
    private var window: NSWindow?

    init(store: ShortcutStore) { self.store = store }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "HyprMac — App Shortcuts"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: ShortcutsView(store: store))
            w.setContentSize(NSSize(width: 680, height: 400))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct ShortcutsView: View {
    @ObservedObject var store: ShortcutStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Click a shortcut field and press the keys. Every shortcut includes ⌥. HyprMac's own ⌥ keys (Tab, N, H, L, ,) are reserved.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if store.shortcuts.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "keyboard").font(.system(size: 28)).foregroundColor(.secondary)
                    Text("No shortcuts yet").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($store.shortcuts) { $shortcut in
                        ShortcutRow(shortcut: $shortcut, store: store)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }

            HStack {
                Button { addApps() } label: { Label("Add App…", systemImage: "plus") }
                Spacer()
            }
        }
        .padding(16)
        .frame(minWidth: 600, minHeight: 300)
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        if panel.runModal() == .OK {
            for url in panel.urls { store.add(appAt: url) }
        }
    }
}

private struct ShortcutRow: View {
    @Binding var shortcut: AppShortcut
    let store: ShortcutStore
    @State private var conflict: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: shortcut.appPath))
                .resizable()
                .frame(width: 24, height: 24)
            Text(shortcut.appName)
                .lineLimit(1)
                .frame(minWidth: 120, alignment: .leading)
            Spacer()
            VStack(alignment: .leading, spacing: 2) {
                ShortcutRecorder(combo: shortcut.combo, store: store) { newCombo in
                    if let owner = store.owner(of: newCombo, except: shortcut.id) {
                        conflict = "Already used by \(owner)"
                    } else {
                        conflict = nil
                        shortcut.combo = newCombo
                    }
                }
                .frame(width: 150, height: 24)
                if let conflict {
                    Text(conflict).font(.caption).foregroundColor(.red)
                }
            }
            Toggle("New window / relaunch", isOn: $shortcut.forceNew)
                .toggleStyle(.checkbox)
                .help("Opens a new window if the app has one, otherwise closes its windows and reopens it in the current workspace (the app is not quit).")
            Button {
                store.remove(shortcut.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove")
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Shortcut recorder

private struct ShortcutRecorder: NSViewRepresentable {
    let combo: KeyCombo?
    let store: ShortcutStore
    let onRecord: (KeyCombo) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let v = RecorderView()
        v.store = store
        return v
    }

    func updateNSView(_ v: RecorderView, context: Context) {
        v.combo = combo
        v.onRecord = onRecord
    }
}

private final class RecorderView: NSView {
    var combo: KeyCombo? { didSet { needsDisplay = true } }
    var onRecord: ((KeyCombo) -> Void)?
    weak var store: ShortcutStore?
    private var hint: String?
    private var recording = false {
        didSet {
            store?.isRecording = recording
            if !recording { hint = nil }
            needsDisplay = true
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        recording = true
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        record(event)
    }

    private func record(_ event: NSEvent) {
        if event.keyCode == 53 {  // Esc
            window?.makeFirstResponder(nil)
            return
        }
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard f.contains(.option) else {
            hint = "Must include ⌥"
            NSSound.beep()
            needsDisplay = true
            return
        }
        let c = KeyCombo(keyCode: event.keyCode, cmd: f.contains(.command), shift: f.contains(.shift),
                         ctrl: f.contains(.control), label: KeyCombo.label(for: event))
        onRecord?(c)
        window?.makeFirstResponder(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        (recording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = recording ? 2 : 1
        path.stroke()

        let text: String
        let color: NSColor
        if recording {
            text = hint ?? "Press ⌥ + key…"
            color = hint == nil ? .secondaryLabelColor : .systemRed
        } else if let combo {
            text = combo.display
            color = .labelColor
        } else {
            text = "Record shortcut"
            color = .tertiaryLabelColor
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: combo != nil && !recording ? .medium : .regular),
            .foregroundColor: color,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attrs)
    }
}
