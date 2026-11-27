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
            let (status, raw) = readAX(element, kAXChildrenAttribute)
            if ![.success, .noValue, .attributeUnsupported].contains(status) {
                result.readErrors[String(status.rawValue), default: 0] += 1
            }
            for child in raw as? [AXUIElement] ?? [] {
                if queue.count >= 4096 { result.truncated = true; break }
                if seen.insert(child).inserted { queue.append((child, level + 1, index)) }
            }
        }
        index += 1
    }
    return result
}
