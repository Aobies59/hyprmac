import AppKit

/// A key combination. ⌥ is always part of it; the other modifiers are optional.
struct KeyCombo: Codable, Equatable {
    var keyCode: UInt16
    var cmd = false
    var shift = false
    var ctrl = false
    /// What to show for the key itself ("K", "Space", "→"...).
    var label: String

    var display: String {
        (ctrl ? "⌃" : "") + "⌥" + (shift ? "⇧" : "") + (cmd ? "⌘" : "") + label
    }

    static func label(for event: NSEvent) -> String {
        let special: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let s = special[event.keyCode] { return s }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

struct AppShortcut: Codable, Identifiable, Equatable {
    var id = UUID()
    var appPath: String
    var combo: KeyCombo?
    /// Open a new window if the app has "New Window", otherwise close its windows and reopen it.
    var forceNew = false

    var appName: String { FileManager.default.displayName(atPath: appPath).replacingOccurrences(of: ".app", with: "") }
    var appURL: URL { URL(fileURLWithPath: appPath) }
}

/// User-defined app shortcuts, saved in UserDefaults.
final class ShortcutStore: ObservableObject {
    private static let key = "appShortcuts"

    @Published var shortcuts: [AppShortcut] = [] {
        didSet { save() }
    }
    /// True while a shortcut field is recording, so existing shortcuts don't fire.
    var isRecording = false

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([AppShortcut].self, from: data) {
            shortcuts = list
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(shortcuts) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    func add(appAt url: URL) {
        shortcuts.append(AppShortcut(appPath: url.path))
    }

    func remove(_ id: UUID) {
        shortcuts.removeAll { $0.id == id }
    }

    /// Name of the app already using this combo (other than `id`), if any.
    func owner(of combo: KeyCombo, except id: UUID) -> String? {
        shortcuts.first { $0.id != id && $0.combo == combo }?.appName
    }

    func match(keyCode: Int64, cmd: Bool, shift: Bool, ctrl: Bool) -> AppShortcut? {
        guard !isRecording else { return nil }
        return shortcuts.first {
            guard let c = $0.combo else { return false }
            return Int64(c.keyCode) == keyCode && c.cmd == cmd && c.shift == shift && c.ctrl == ctrl
        }
    }
}
