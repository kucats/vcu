import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// `semantic`: an accessibility action on one named element (AXPress, AXFocused, AXValue). It moves no pointer
/// and types into nothing else, so it may run while the screen is locked (the 24 h Mac's normal state).
/// Synthetic events (key, type, click) still need an unlocked console: they go wherever focus is.
@MainActor func inputAllowed(_ pid: pid_t, semantic: Bool = false) throws {
    let state = session()
    guard state["onConsole"] as? Bool == true, semantic || state["locked"] as? Bool == false else {
        throw Failure(semantic ? "Input requires the console session" : "Synthetic input requires an active unlocked console session")
    }
    guard NSRunningApplication(processIdentifier: pid) != nil else { throw Failure("PID is not a running app") }
}
@MainActor func send(_ command: String, pid: pid_t, args: [String], tap: Bool) throws -> JSON {
    try inputAllowed(pid)
    guard CGPreflightPostEventAccess() else { throw Failure("Event posting preflight denied") }
    let source = CGEventSource(stateID: .privateState)
    let target = tap ? "session tap" : "pid"
    func post(_ down: CGEvent?, _ up: CGEvent?) throws {
        guard let down, let up else { throw Failure("CGEvent creation failed") }
        try inputAllowed(pid)
        if tap {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                throw Failure("Session tap comparison requires target PID frontmost")
            }
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        } else {
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }
    func key(_ code: CGKeyCode, text: String? = nil) throws {
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        if let text {
            let units = Array(text.utf16)
            down?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            up?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        try post(down, up)
    }
    switch command {
    case "key":
        let keys = ["return": kVK_Return, "enter": kVK_Return, "escape": kVK_Escape,
                    "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete,
                    "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow]
        guard let code = keys[args[0].lowercased()] else { throw Failure("Supported keys: " + keys.keys.sorted().joined(separator: ", ")) }
        try key(CGKeyCode(code))
    case "type":
        for scalar in args[0].unicodeScalars { try key(0, text: String(scalar)) }
    default:
        guard let x = Double(args[0]), let y = Double(args[1]), x.isFinite, y.isFinite else {
            throw Failure("Expected finite global Quartz coordinates")
        }
        let point = CGPoint(x: x, y: y)
        let visible = try windows().filter { $0.onScreen && $0.bounds.contains(point) }
        guard visible.contains(where: { $0.pid == pid }), !tap || visible.first?.pid == pid else {
            throw Failure("Point is outside a visible target window or occluded for session posting")
        }
        try post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                 CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left))
    }
    return ["status": "posted", "target": target, "deliveryVerified": false]
}
