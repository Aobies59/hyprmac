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
        guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return false }
        if let s = size(el), s.width < 50 || s.height < 50 { return false }
        return true
    }
}
