import ApplicationServices
import Foundation

func readAX(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
    var value: CFTypeRef?
    let code = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return (code, value)
}
func checked(_ code: AXError, _ operation: String) throws {
    if code != .success { throw Failure("\(operation) returned AXError \(code.rawValue)") }
}

/// Children of an element; for the application also its windows. While the screen is locked AppKit drops the
/// windows from the application's AXChildren (only the menu bar is left), but AXWindows and AXMainWindow still
/// resolve.
func axChildren(_ element: AXUIElement, isApp: Bool) -> (AXError, [AXUIElement]) {
    let (status, raw) = readAX(element, kAXChildrenAttribute)
    var out = raw as? [AXUIElement] ?? []
    if isApp {
        out += readAX(element, kAXWindowsAttribute).1 as? [AXUIElement] ?? []
        for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            if let w = readAX(element, name).1, CFGetTypeID(w) == AXUIElementGetTypeID() { out.append(w as! AXUIElement) }
        }
    }
    return (status, out)
}
struct Tree {
    var elements: [AXUIElement] = []
    var lines: [String] = []
    var truncated = false
    var readErrors = [String: Int]()
}
func tree(_ pid: pid_t, depth: Int, stopAt: Int? = nil) throws -> Tree {
    guard AXIsProcessTrusted() else { throw Failure("Accessibility preflight denied") }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
    // Chromium/Electron apps expose their web content to AX only when asked (AXManualAccessibility),
    // other apps when an assistive client sets AXEnhancedUserInterface.
    _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    var result = Tree()
    var queue = [(root, 0, -1)]
    var seen: Set<AXUIElement> = [root]
    let start = now()
    var index = 0
    while index < queue.count {
        if elapsed(start) > 10_000 { result.truncated = true; break }
        let (element, level, parent) = queue[index]
        let (code, roleValue) = readAX(element, kAXRoleAttribute)
        if index == 0 { try checked(code, "AXRole") }
        let role = roleValue as? String ?? "unknown"
        result.elements.append(element)
        var fields = ["\(index) \(role)", "parent=\(parent)"]
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if role == "AXSecureTextField" && attr == kAXValueAttribute { continue }
            let (_, raw) = readAX(element, attr)
            if let text = (raw as? String) ?? (raw as? NSNumber)?.stringValue {
                fields.append("\(attr)=\(text.debugDescription)")
            }
        }
        var actions: CFArray?
        AXUIElementCopyActionNames(element, &actions)
        fields.append("actions=\(actions as? [String] ?? [])")
        var names: CFArray?
        AXUIElementCopyAttributeNames(element, &names)
        let settable = (names as? [String] ?? []).filter {
            var flag = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, $0 as CFString, &flag) == .success && flag.boolValue
        }
        fields.append("settable=\(settable)")
        result.lines.append(String(repeating: "  ", count: level) + fields.joined(separator: " "))
        if stopAt == index { break }
        if level < depth {
            let (status, kids) = axChildren(element, isApp: index == 0)
            if ![.success, .noValue, .attributeUnsupported].contains(status) {
                result.readErrors[String(status.rawValue), default: 0] += 1
            }
            for child in kids {
                if queue.count >= 4096 { result.truncated = true; break }
                if seen.insert(child).inserted { queue.append((child, level + 1, index)) }
            }
        }
        index += 1
    }
    return result
}

/// Light breadth-first search: the first element whose role matches (or any role for "*") and whose
/// title, description or value contains `text`. Reads only those four attributes, so it is far cheaper
/// than `tree` on Electron apps (no action or settable listing), and it returns the element itself,
/// so callers act on what they found instead of on an index into another walk.
func findElement(_ pid: pid_t, role wanted: String, text: String, budgetMs: Double = 15_000) throws -> (AXUIElement, String, Int)? {
    guard AXIsProcessTrusted() else { throw Failure("Accessibility preflight denied") }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
    _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    var queue = [root]
    var seen: Set<AXUIElement> = [root]
    let start = now()
    var index = 0
    while index < queue.count, elapsed(start) < budgetMs {
        let element = queue[index]
        index += 1
        let role = readAX(element, kAXRoleAttribute).1 as? String ?? ""
        if role == wanted && text.isEmpty { return (element, role, index - 1) }   // "" = the first element of that role
        if wanted == "*" || role == wanted {
            for attr in [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute] {
                if role == "AXSecureTextField" && attr == kAXValueAttribute { continue }
                if let s = readAX(element, attr).1 as? String, s.contains(text) { return (element, role, index - 1) }
            }
        }
        for child in axChildren(element, isApp: index == 1).1 where queue.count < 20_000 {
            if seen.insert(child).inserted { queue.append(child) }
        }
    }
    return nil
}
