import AppKit

/// Optional troubleshooting log at ~/Library/Logs/HyprMac.log.
/// Turn on with: defaults write local.hyprmac debugLog -bool true (then restart HyprMac).
enum DebugLog {
    static let enabled = UserDefaults.standard.bool(forKey: "debugLog")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HyprMac.log")
    private static let queue = DispatchQueue(label: "hyprmac.debuglog")
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = "\(formatter.string(from: Date())) \(message())\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            } else {
                try? line.write(to: url, atomically: false, encoding: .utf8)
            }
        }
    }

    static var frontmost: String {
        let a = NSWorkspace.shared.frontmostApplication
        return "\(a?.localizedName ?? "-")(\(a?.processIdentifier ?? 0))"
    }
}

extension WindowManager {
    /// Debug: what the frontmost app's windows look like, and why they are or aren't managed.
    func debugDescribeFront() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "no front app" }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.25)
        var parts = ["front \(app.localizedName ?? "-") bundle=\(app.bundleIdentifier ?? "-") policy=\(app.activationPolicy.rawValue) managedApp=\(isManagedApp(app))"]
        let list = AX.windows(ofApp: el)
        parts.append("axWindows=\(list.map { String($0.count) } ?? "nil")")
        for w in list ?? [] {
            let id = AX.windowID(w)
            let s = AX.size(w)
            parts.append("[id=\(id.map(String.init) ?? "-") role=\(AX.string(w, kAXRoleAttribute) ?? "-") sub=\(AX.string(w, kAXSubroleAttribute) ?? "-") size=\(s.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-") fs=\(AX.bool(w, "AXFullScreen").map(String.init) ?? "-") manageable=\(AX.isManageable(w)) tracked=\(id.map { windows[$0] != nil } ?? false)]")
        }
        let cg = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier }
            .map { "cg#\($0[kCGWindowNumber as String] ?? 0) layer=\($0[kCGWindowLayer as String] ?? 0) on=\($0[kCGWindowIsOnscreen as String] ?? 0) spaces=\(Spaces.spaces(of: ($0[kCGWindowNumber as String] as? CGWindowID) ?? 0))" }
        parts.append(contentsOf: cg)
        return parts.joined(separator: " ")
    }
}
