import ApplicationServices
import AppKit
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

struct Reachability {
    var nodes = 0
    var webAreas = 0
    var maxDepth = 0
    var timedOut = false
}

/// Lightweight, time-bounded walk for lock-state experiments.
func reachable(_ root: AXUIElement, budgetMs: Double = 2_000) -> Reachability {
    AXUIElementSetMessagingTimeout(root, 0.25)
    var result = Reachability()
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var seen: Set<AXUIElement> = [root]
    let start = now()
    var index = 0
    while index < queue.count {
        if elapsed(start) >= budgetMs { result.timedOut = true; break }
        let (element, depth) = queue[index]
        index += 1
        result.nodes += 1
        result.maxDepth = max(result.maxDepth, depth)
        if (readAX(element, kAXRoleAttribute).1 as? String) == "AXWebArea" { result.webAreas += 1 }
        let kids = axChildren(element, isApp: depth == 0 && index == 1).1
        for child in kids where queue.count < 20_000 {
            if seen.insert(child).inserted { queue.append((child, depth + 1)) }
        }
    }
    return result
}

func errorCode(_ code: AXError) -> Int { Int(code.rawValue) }

func lockProbe(_ pid: pid_t) throws -> JSON {
    guard AXIsProcessTrusted() else { throw Failure("Accessibility preflight denied") }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    var attrs: JSON = [:]
    for name in [kAXChildrenAttribute, kAXWindowsAttribute, kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        let (code, raw) = readAX(app, name)
        attrs[name as String] = ["code": errorCode(code), "count": (raw as? [AXUIElement])?.count ?? (raw == nil ? 0 : 1)]
    }
    let wins = try windows().filter { $0.pid == pid }
    let axWindows = readAX(app, kAXWindowsAttribute).1 as? [AXUIElement] ?? []
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.5)
    var perWindow = [JSON]()
    for win in wins {
        let point = CGPoint(x: win.bounds.midX, y: win.bounds.midY)
        var sysHit: AXUIElement?
        let sysCode = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &sysHit)
        var appHit: AXUIElement?
        let appCode = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &appHit)
        let matching = axWindows.filter { (readAX($0, kAXTitleAttribute).1 as? String) == win.title }
        let windowChildren = matching.map { element -> JSON in
            let (childCode, children) = readAX(element, kAXChildrenAttribute)
            let tree = reachable(element)
            return ["children": ["code": errorCode(childCode), "count": (children as? [AXUIElement])?.count ?? 0],
                    "reachableWithin2s": ["nodes": tree.nodes, "webAreas": tree.webAreas,
                                          "maxDepth": tree.maxDepth, "timedOut": tree.timedOut]]
        }
        perWindow.append(["window": win.json, "center": ["x": point.x, "y": point.y],
                          "systemHitTest": ["code": errorCode(sysCode), "hit": sysHit != nil],
                          "appHitTest": ["code": errorCode(appCode), "hit": appHit != nil],
                          "axWindowTitleMatches": matching.count, "axWindowResults": windowChildren])
    }
    return ["pid": pid, "appAttributes": attrs, "windows": perWindow]
}

nonisolated(unsafe) private var observerEventCount = 0
private func observerCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    observerEventCount += 1
}

func hold(_ pid: pid_t, seconds: Int) throws -> JSON {
    guard AXIsProcessTrusted() else { throw Failure("Accessibility preflight denied") }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    var observer: AXObserver?
    let createCode = AXObserverCreate(pid, observerCallback, &observer)
    var registrations = [JSON]()
    if createCode == .success, let observer {
        for note in [kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification,
                     kAXUIElementDestroyedNotification, kAXFocusedUIElementChangedNotification] {
            let code = AXObserverAddNotification(observer, app, note as CFString, nil)
            registrations.append(["notification": note as String, "code": errorCode(code)])
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }
    let until = Date().addingTimeInterval(TimeInterval(seconds))
    let started = Date()
    var samples = [JSON]()
    while Date() < until {
        let snapshot = reachable(app)
        let sample: JSON = ["phase": "holdSample", "elapsedSeconds": Int(Date().timeIntervalSince(started)),
                            "nodes": snapshot.nodes, "webAreas": snapshot.webAreas,
                            "maxDepth": snapshot.maxDepth, "timedOut": snapshot.timedOut,
                            "session": lockState()]
        samples.append(sample)
        if let data = try? JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys, .withoutEscapingSlashes]) {
            FileHandle.standardOutput.write(data + Data([10]))
        }
        CFRunLoopRunInMode(.defaultMode, min(5, max(0.1, until.timeIntervalSinceNow)), true)
    }
    return ["pid": pid, "seconds": seconds, "observerCreateCode": errorCode(createCode),
            "registrations": registrations, "observerEvents": observerEventCount, "samples": samples]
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
