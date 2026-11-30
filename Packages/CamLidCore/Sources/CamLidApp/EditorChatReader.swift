import AppKit
import ApplicationServices
import CamLidCore

/// Reads one fact from an editor's window: whether its chat shows the Cancel button, which is there only while an answer is
/// being written. It reads roles and button descriptions, never text, values or titles; it performs no action and takes no
/// screenshot. It needs the Accessibility permission, and answers `false` without it or in a test host, which never inspect
/// a real app. One serialized caller: the process poll.
enum EditorChatReader {
    private static let maximumNodes = 4_000
    private static let budgetSeconds = 0.8
    private static let maximumLabel = 200
    private static let lock = NSLock()
    nonisolated(unsafe) private static var switchedOn: Set<Int32> = []

    /// Pure: a button whose description starts with one of the editor's Cancel labels.
    static func isCancelButton(role: String?, description: String?, labelPrefixes: [String]) -> Bool {
        guard role == "AXButton", let description else { return false }
        return labelPrefixes.contains { description.hasPrefix($0) }
    }

    static func chatBusy(pid: Int32, labelPrefixes: [String]) -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app", AXIsProcessTrusted(), !labelPrefixes.isEmpty else { return false }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        lock.lock()
        let first = switchedOn.insert(pid).inserted
        lock.unlock()
        if first {
            // Chromium builds its accessibility tree only once asked, as a screen reader does. It stays on until the editor restarts.
            AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows) == .success,
              let roots = windows as? [AXUIElement] else { return false }
        let deadline = ContinuousTime.now + budgetSeconds
        var stack = Array(roots.reversed())
        var visited = 0
        while let element = stack.popLast(), visited < maximumNodes, ContinuousTime.now < deadline {
            visited += 1
            AXUIElementSetMessagingTimeout(element, 0.1)
            let role = string(element, kAXRoleAttribute)
            if role == "AXButton",
               isCancelButton(role: role, description: string(element, kAXDescriptionAttribute), labelPrefixes: labelPrefixes) {
                return true
            }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
               let list = children as? [AXUIElement] {
                stack.append(contentsOf: list.reversed())
            }
        }
        return false
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        let text = unsafeBitCast(value, to: CFString.self)
        return CFStringGetLength(text) <= maximumLabel ? text as String : nil
    }
}
