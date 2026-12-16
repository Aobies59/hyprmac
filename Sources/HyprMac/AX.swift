import AppKit
import ApplicationServices

// MARK: - Private APIs (widely used by window managers such as yabai, AeroSpace, AltTab)

/// Maps an AX window element to its stable CoreGraphics window id.
@_silgen_name("_AXUIElementGetWindow")
@discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Enables/disables system "symbolic hotkeys" such as the native Cmd+Tab app switcher.
@_silgen_name("CGSSetSymbolicHotKeyEnabled")
@discardableResult
func CGSSetSymbolicHotKeyEnabled(_ hotKey: Int32, _ isEnabled: Bool) -> Int32

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> Int32

/// Spaces a set of windows belong to. Empty for windows that are ordered out (invisible).
@_silgen_name("CGSCopySpacesForWindows")
func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> CFArray?

@_silgen_name("CGSCopyManagedDisplaySpaces")
func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> CFArray?

enum Spaces {
    private static let allSpacesMask: Int32 = 0x7

    static func spaces(of id: CGWindowID) -> Set<UInt64> {
        let arr = [NSNumber(value: id)] as CFArray
        guard let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), allSpacesMask, arr) as? [NSNumber] else { return [] }
        return Set(spaces.map { $0.uint64Value })
    }

    /// The Space currently shown on each display.
    static func visibleSpaces() -> Set<UInt64> {
        guard let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]] else { return [] }
        var ids = Set<UInt64>()
        for d in displays {
            guard let cur = d["Current Space"] as? [String: Any] else { continue }
            if let id = (cur["ManagedSpaceID"] ?? cur["id64"]) as? NSNumber { ids.insert(id.uint64Value) }
        }
        return ids
    }
}

enum SymbolicHotKey {
    static let commandTab: Int32 = 1
    static let commandShiftTab: Int32 = 2

    static func setNativeCommandTab(enabled: Bool) {
        CGSSetSymbolicHotKeyEnabled(commandTab, enabled)
        CGSSetSymbolicHotKeyEnabled(commandShiftTab, enabled)
    }
}

// MARK: - Accessibility helpers

enum AX {
    static func copy(_ el: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, name as CFString, &value)
        return (err, value)
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        copy(el, name).1 as? String
    }

    static func bool(_ el: AXUIElement, _ name: String) -> Bool? {
        (copy(el, name).1 as? NSNumber)?.boolValue
    }

    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = copy(el, name).1, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// Returns nil when the app did not answer (e.g. it is busy), so callers
    /// can tell "no windows" apart from "unknown".
    static func windows(ofApp app: AXUIElement) -> [AXUIElement]? {
        let (err, v) = copy(app, kAXWindowsAttribute)
        if err == .noValue || err == .attributeUnsupported { return [] }
        guard err == .success, let v else { return nil }
        return (v as? [AXUIElement]) ?? []
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        (copy(el, kAXChildrenAttribute).1 as? [AXUIElement]) ?? []
    }

    static func press(_ el: AXUIElement) -> Bool {
        AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(el, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func position(_ el: AXUIElement) -> CGPoint? {
        guard let v = copy(el, kAXPositionAttribute).1, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        AXValueGetValue(v as! AXValue, .cgPoint, &p)
        return p
    }

    static func size(_ el: AXUIElement) -> CGSize? {
        guard let v = copy(el, kAXSizeAttribute).1, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        AXValueGetValue(v as! AXValue, .cgSize, &s)
        return s
    }

    static func setPosition(_ el: AXUIElement, _ point: CGPoint) {
        var p = point
        if let v = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, v)
        }
    }

    static func set(_ el: AXUIElement, _ name: String, _ value: Bool) {
        AXUIElementSetAttributeValue(el, name as CFString, (value ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    /// Only real, user-facing windows are managed (no sheets, popovers, tooltips, panels...).
    static func isManageable(_ el: AXUIElement) -> Bool {
        guard string(el, kAXRoleAttribute) == kAXWindowRole else { return false }
        let subrole = string(el, kAXSubroleAttribute)
        if subrole == kAXUnknownSubrole { return coversDisplay(el) }  // fullscreen games
        guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return false }
        if let s = size(el), s.width < 50 || s.height < 50 { return false }
        return true
    }

    /// True if the window is at least as big as one of the displays. Fullscreen games that take
    /// over the display report an unusual window type; this lets them in without letting in
    /// tooltips and other small odd windows.
    static func coversDisplay(_ el: AXUIElement) -> Bool {
        guard let s = size(el) else { return false }
        return NSScreen.screens.contains { s.width >= $0.frame.width && s.height >= $0.frame.height }
    }
}

// MARK: - Forceful focus (the method AltTab and yabai use)

/// Brings a window's process to the front and makes that window key through the window server
/// (SkyLight), marked as user-generated. Plain app activation can be refused, for example while
/// a fullscreen game is in front. Returns false if the private functions are unavailable.
enum FrontProcess {
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let getPSN: GetPSN? = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        .flatMap { dlsym($0, "GetProcessForPID") }
        .map { unsafeBitCast($0, to: GetPSN.self) }
    private static let setFront: SetFront? = skyLight.flatMap { dlsym($0, "_SLPSSetFrontProcessWithOptions") }
        .map { unsafeBitCast($0, to: SetFront.self) }
    private static let postRecord: PostRecord? = skyLight.flatMap { dlsym($0, "SLPSPostEventRecordTo") }
        .map { unsafeBitCast($0, to: PostRecord.self) }

    private static let userGenerated: UInt32 = 0x200
    static var isAvailable: Bool { getPSN != nil && setFront != nil && postRecord != nil }

    @discardableResult
    static func focus(pid: pid_t, window: CGWindowID) -> Bool {
        guard let getPSN, let setFront, let postRecord else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        guard setFront(&psn, window, userGenerated) == .success else { return false }
        // Make the window key: two synthetic window-server event records (press, release).
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: window) { for (i, b) in $0.enumerated() { bytes[0x3c + i] = b } }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = bytes.withUnsafeMutableBufferPointer { postRecord(&psn, $0.baseAddress!) }
        bytes[0x08] = 0x02
        _ = bytes.withUnsafeMutableBufferPointer { postRecord(&psn, $0.baseAddress!) }
        return true
    }
}

/// Window level for overlays: above everything, including fullscreen games that capture the display.
enum OverlayLevel {
    static let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
}
