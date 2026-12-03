import AppKit
import ApplicationServices
import Foundation

public enum AccessibilityInspector {
    public static func isTrusted(promptIfNeeded: Bool = false) -> Bool {
        if promptIfNeeded {
            // Avoid referencing the global C var directly under Swift 6 strict concurrency
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: kCFBooleanTrue!] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func isInputMonitoringGranted() -> Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    public static func requestInputMonitoringPermission() -> Bool {
        CGRequestListenEventAccess()
    }

    public static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Inspects the UI element at the given Quartz screen coordinate to determine
    /// whether a quick middle-click should pass through (e.g. browser link, tab, or excluded app).
    public static func isPassthroughTarget(
        at quartzPoint: CGPoint,
        excludedBundleIDs: Set<String>
    ) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.04)

        var elementRef: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(quartzPoint.x),
            Float(quartzPoint.y),
            &elementRef
        )
        guard result == .success, let hitElement = elementRef else {
            return false
        }

        var pid: pid_t = 0
        if AXUIElementGetPid(hitElement, &pid) == .success,
           let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
           excludedBundleIDs.contains(bundleID) {
            return true
        }

        // Walk up ancestor levels so text/span nodes inside links/tabs are detected properly.
        var current: AXUIElement? = hitElement
        for _ in 0..<10 {
            guard let el = current else { break }
            AXUIElementSetMessagingTimeout(el, 0.03)

            if let role = copyStringAttribute(el, attribute: kAXRoleAttribute as CFString) {
                if role == "AXLink" || role == "AXTab" {
                    return true
                }
            }

            if let subrole = copyStringAttribute(el, attribute: kAXSubroleAttribute as CFString) {
                if subrole == "AXTabButton" || subrole == "AXCloseButton" {
                    return true
                }
            }

            if hasURLAttribute(el) {
                return true
            }

            var parentValue: AnyObject?
            let parentErr = AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentValue)
            if parentErr == .success, let parent = parentValue {
                // AXUIElement is a CFTypeRef
                current = unsafeDowncast(parent, to: AXUIElement.self)
            } else {
                break
            }
        }

        return false
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func hasURLAttribute(_ element: AXUIElement) -> Bool {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success,
              let value else {
            return false
        }
        if let url = value as? URL {
            return !url.absoluteString.isEmpty
        }
        if let str = value as? String {
            return !str.isEmpty
        }
        return false
    }
}
