import AppKit
import ApplicationServices
import Carbon.HIToolbox

private let findAttrs = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                         kAXValueAttribute, kAXChildrenAttribute]

private func multi(_ e: AXUIElement) -> (AXError, [Any?]) {
    var values: CFArray?
    let code = AXUIElementCopyMultipleAttributeValues(e, findAttrs as CFArray,
                                                       AXCopyMultipleAttributeOptions(rawValue: 0), &values)
    return (code, (values as? [Any])?.map { $0 is NSNull ? nil : $0 } ?? [])
}

private func matches(_ values: [Any?], role: String, label: String) -> Bool {
    guard values.count >= 4 else { return false }
    let r = values[0] as? String ?? ""
    guard role == "*" || role == r else { return false }
    return [values[1], values[2], values[3]].contains { ($0 as? String)?.localizedCaseInsensitiveContains(label) == true }
}

private func batchedFind(_ pid: pid_t, role: String, label: String) throws -> (AXUIElement?, Int, Int, Int) {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
    _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    var queue = [root]; var seen: Set<AXUIElement> = [root]; var idx = 0; var visited = 0; var lastCode = 0
    while idx < queue.count && visited < 20000 {
        let e = queue[idx]; idx += 1; visited += 1
        let (code, vals) = multi(e); lastCode = errorCode(code)
        if matches(vals, role: role, label: label) { return (e, visited, lastCode, 0) }
        if let kids = vals.count > 4 ? vals[4] as? [AXUIElement] : nil {
            for kid in kids where seen.insert(kid).inserted && queue.count < 20000 { queue.append(kid) }
        }
    }
    return (nil, visited, lastCode, 0)
}

private func predicateFind(_ pid: pid_t, role: String, label: String) -> (AXError, Int, AXUIElement?) {
    let root = AXUIElementCreateApplication(pid)
    var queue = [root]; var seen: Set<AXUIElement> = [root]; var idx = 0; var webAreas = [AXUIElement]()
    while idx < queue.count && idx < 20000 {
        let e = queue[idx]; idx += 1
        let r = readAX(e, kAXRoleAttribute).1 as? String ?? ""
        if r == "AXWebArea" { webAreas.append(e) }
        for c in axChildren(e, isApp: idx == 1).1 where seen.insert(c).inserted && queue.count < 20000 { queue.append(c) }
    }
    guard !webAreas.isEmpty else { return (.noValue, 0, nil) }
    let key = role == "*" ? "AXAnyTypeSearchKey" : role.replacingOccurrences(of: "AX", with: "") + "SearchKey"
    for area in webAreas {
        let params: [String: Any] = ["AXSearchKey": key, "AXSearchText": label, "AXResultsLimit": 50,
                                     "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false]
        var raw: CFTypeRef?
        let code = AXUIElementCopyParameterizedAttributeValue(area, "AXUIElementsForSearchPredicate" as CFString,
                                                               params as CFDictionary, &raw)
        if code == .success, let items = raw as? [AXUIElement], let found = items.first { return (code, webAreas.count, found) }
        if code != .success && code != .noValue { return (code, webAreas.count, nil) }
        if code == .success { return (code, webAreas.count, nil) }
    }
    return (.noValue, webAreas.count, nil)
}

func find2(_ pid: pid_t, role: String, label: String, predicate: Bool) throws -> JSON {
    let started = now(); let (found, visited, batchCode, _) = try batchedFind(pid, role: role, label: label)
    let batchMs = elapsed(started)
    var result: JSON = ["status": found == nil ? "notFound" : "ok", "method": "multipleAttributeValues",
                        "nodesVisited": visited, "ms": batchMs, "lastAXError": batchCode]
    if let found { result["matchedRole"] = readAX(found, kAXRoleAttribute).1 as? String ?? "" }
    if predicate {
        let t = now(); let (code, visitedWebAreas, hit) = predicateFind(pid, role: role, label: label)
        result["predicate"] = ["supported": code == .success || code == .noValue,
                               "axError": errorCode(code), "webAreasVisited": visitedWebAreas,
                               "found": hit != nil, "ms": elapsed(t),
                               "matchedRole": hit.flatMap { readAX($0, kAXRoleAttribute).1 as? String } ?? ""]
    }
    return result
}

private func readText(_ e: AXUIElement) -> String? { readAX(e, kAXValueAttribute).1 as? String }
private func rangeValue(_ location: Int, _ length: Int) -> AXValue? {
    var range = CFRange(location: location, length: length)
    return AXValueCreate(.cfRange, &range)
}
private func changed(_ e: AXUIElement, _ before: String?) -> Bool { readText(e) != before }
private func postKey(_ pid: pid_t, _ code: CGKeyCode, flags: CGEventFlags = []) throws {
    let src = CGEventSource(stateID: .privateState)
    guard let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) else { throw Failure("CGEvent creation failed") }
    down.flags = flags; up.flags = flags
    down.postToPid(pid); up.postToPid(pid)
}
private func menuSelectAll(_ pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    guard let rawBar = readAX(app, kAXMenuBarAttribute).1,
          CFGetTypeID(rawBar) == AXUIElementGetTypeID(),
          let menus = readAX(rawBar as! AXUIElement, kAXChildrenAttribute).1 as? [AXUIElement] else { return false }
    for menu in menus where ((readAX(menu, kAXTitleAttribute).1 as? String) ?? "").localizedCaseInsensitiveContains("Edit") {
        guard let code = readAX(menu, kAXChildrenAttribute).1 as? [AXUIElement] else { continue }
        for item in code where ((readAX(item, kAXTitleAttribute).1 as? String) ?? "").localizedCaseInsensitiveContains("Select All") {
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
    }
    return false
}

@MainActor func textMatrix(_ pid: pid_t, role: String, label: String, text: String) throws -> JSON {
    // This matrix includes posted keyboard events, so reject a locked session before any edits occur.
    try inputAllowed(pid)
    guard let (e, _, _) = try findElement(pid, role: role, text: label) else { throw Failure("Text element not found") }
    let original = readText(e) ?? ""
    var steps = [JSON]()
    func record(_ name: String, _ before: String?) { let after = readText(e); steps.append(["step": name, "changed": after != before, "value": after ?? NSNull() as Any]) }
    let before1 = readText(e)
    if let range = rangeValue(original.utf16.count, 0) { _ = AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, range as CFTypeRef) }
    _ = AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, text as CFString)
    record("selectedRangeThenInsert", before1)
    let before2 = readText(e); _ = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString); record("setValue", before2)
    let before3 = readText(e); if CGPreflightPostEventAccess() { _ = try send("type", pid: pid, args: [text], tap: false) }; record("postedUnicode", before3)
    let afterInsert = readText(e) ?? ""
    let before4 = readText(e)
    if let range = rangeValue(0, afterInsert.utf16.count) { _ = AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, range as CFTypeRef) }
    _ = AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, "" as CFString); record("selectAllRangeThenEmpty", before4)
    let before5 = readText(e); try postKey(pid, CGKeyCode(kVK_Delete)); record("postedDelete", before5)
    let before6 = readText(e); let selected = menuSelectAll(pid); if selected { try postKey(pid, CGKeyCode(kVK_Delete)) }; record("menuSelectAllThenDelete", before6)
    let current = readText(e) ?? ""
    let restoredByAX = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, original as CFString) == .success
    if readText(e) != original, CGPreflightPostEventAccess() {
        if let range = rangeValue(0, current.utf16.count) { _ = AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, range as CFTypeRef) }
        _ = AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, original as CFString)
    }
    return ["status": "ok", "originalValue": original, "steps": steps,
            "restoreReadBack": readText(e) == original, "restoreAXSetReturnedSuccess": restoredByAX]
}
