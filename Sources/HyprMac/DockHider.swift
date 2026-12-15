import Foundation

/// Keeps the Dock out of the way while HyprMac runs.
///
/// The Dock process can't simply be killed (it also runs Mission Control, Spaces and app
/// switching, and macOS restarts it at once), so we turn on auto-hide with a huge reveal delay:
/// the Dock never shows. The user's original settings are remembered and put back on quit,
/// and they survive a HyprMac crash (they're kept until a clean restore).
enum DockHider {
    private static let domain = "com.apple.dock"
    private static let hiddenDelay = 1000.0
    private static let savedKey = "dockOriginalSettings"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "hideDock") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hideDock") }
    }

    /// Hides the Dock (if enabled). `afterRestart` runs once the Dock has relaunched.
    static func apply(afterRestart: @escaping () -> Void = {}) {
        guard enabled else { return }
        let autohide = read("autohide") as? Bool ?? false
        let delay = read("autohide-delay") as? Double

        if UserDefaults.standard.dictionary(forKey: savedKey) == nil {
            var original: [String: Any] = ["autohide": autohide]
            if let delay { original["delay"] = delay }
            UserDefaults.standard.set(original, forKey: savedKey)
        }
        guard !(autohide && delay == hiddenDelay) else { return }  // already hidden: no Dock flicker
        write("autohide", true)
        write("autohide-delay", hiddenDelay)
        restartDock(then: afterRestart)
    }

    /// Puts the user's own Dock settings back.
    static func restore(afterRestart: @escaping () -> Void = {}) {
        guard let original = UserDefaults.standard.dictionary(forKey: savedKey) else { return }
        write("autohide", original["autohide"] as? Bool ?? false)
        if let delay = original["delay"] as? Double {
            write("autohide-delay", delay)
        } else {
            CFPreferencesSetAppValue("autohide-delay" as CFString, nil, domain as CFString)
        }
        CFPreferencesAppSynchronize(domain as CFString)
        UserDefaults.standard.removeObject(forKey: savedKey)
        restartDock(then: afterRestart)
    }

    private static func read(_ key: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    private static func write(_ key: String, _ value: Any) {
        CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }

    /// The Dock only picks up these settings when it restarts.
    private static func restartDock(then: @escaping () -> Void) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
        p.waitUntilExit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: then)
    }
}
