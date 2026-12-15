import Foundation
import ServiceManagement

/// Starts HyprMac when you log in, using the system login-items service (macOS 13+).
/// On by default; the choice is kept in UserDefaults and mirrored to the system.
enum LaunchAtLogin {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "launchAtLogin") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "launchAtLogin")
            sync()
        }
    }

    /// Makes the system login item match the saved choice.
    static func sync() {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled { try service.register() }
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            NSLog("HyprMac: login item update failed: \(error.localizedDescription)")
        }
    }

    static var isActive: Bool { SMAppService.mainApp.status == .enabled }
}
