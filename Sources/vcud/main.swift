import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VCUCore
import VDisplay

typealias Obj = [String: Any]
enum EngineError: Error, LocalizedError {
    case bad(String)
    var errorDescription: String? {
        if case .bad(let s) = self { return s }
        return nil
    }
}
func fail(_ s: String) -> EngineError { .bad(s) }
func iso() -> String { ISO8601DateFormatter().string(from: Date()) }
func jsonLine(_ o: Any) -> Data {
    ((try? JSONSerialization.data(
        withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]))
        ?? Data("{}".utf8)) + Data([10])
}

struct Audit {
    let url: URL
    func write(client: String, method: String, params: Obj, result: String, ms: Double) {
        let row = AuditRedaction.fields(
            client: client, method: method, params: params, result: result, timingMs: ms)
        if let fh = FileHandle(forWritingAtPath: url.path) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: jsonLine(row))
        } else {
            Foundation.FileManager().createFile(
                atPath: url.path, contents: jsonLine(row), attributes: [.posixPermissions: 0o600])
        }
        chmod(url.path, 0o600)
    }
}

final class Engine {
    let base = Foundation.FileManager().homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/vcu", isDirectory: true)
    var allowed: Set<String> = [
        "com.google.antigravity", "com.google.Chrome", "com.apple.systempreferences",
    ]
    var darkEnabled = true, assertion: IOPMAssertionID = 0, savedBrightness: Float = 0.5, dark = false
    var running = true, killed = false, lastIdle = 0.0, audit: Audit!
    var wakeAssertions: Set<IOPMAssertionID> = [], originalPositions: [String: CGPoint] = [:]
    struct Handle {
        let pid: pid_t
        let element: AXUIElement
        let role: String
        let label: String
        let labelDepth: Int
    }
    var handles: [String: Handle] = [:]
    var handleOrder: [String] = []
    var virtualReady = false
    var dockOnMain = true
    var lastDockAttempt: TimeInterval?
    var dockAttemptFile: URL { base.appendingPathComponent("dock-home.attempt") }
    init() throws {
        try Foundation.FileManager().createDirectory(
            at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        audit = Audit(url: base.appendingPathComponent("audit.jsonl"))
        let config = base.appendingPathComponent("config.json")
        if let d = try? Data(contentsOf: config),
            let c = try? JSONSerialization.jsonObject(with: d) as? Obj
        {
            if let a = c["allowedApps"] as? [String] { allowed = Set(a) }
            darkEnabled = c["darkButAwake"] as? Bool ?? true
            dockOnMain = c["dockOnMain"] as? Bool ?? true
        } else {
            try? jsonLine(["allowedApps": Array(allowed).sorted(), "darkButAwake": true, "dockOnMain": true]).write(
                to: config, options: .atomic)
        }
        if let modified = try? dockAttemptFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            lastDockAttempt = ProcessInfo.processInfo.systemUptime - max(0, Date().timeIntervalSince(modified))
        }
        chmod(base.path, 0o700)
    }
    /// Whether screen lock (password after sleep) is on. sysadminctl is a process launch, so the answer is cached
    /// for 30 s: the power loop asks twice a second.
    var lockCache: (at: Date, on: Bool)? = nil
    func lockOn() -> Bool {
        if let c = lockCache, Date().timeIntervalSince(c.at) < 30 { return c.on }
        let on = queryLockOn()
        lockCache = (Date(), on)
        return on
    }
    func queryLockOn() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysadminctl")
        p.arguments = ["-screenLock", "status"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try? p.run()
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(data: d, encoding: .utf8) ?? ""
        return !s.contains("screenLock is off")
    }
    func consoleState() -> (onConsole: Bool, locked: Bool) {
        let x = CGSessionCopyCurrentDictionary() as? Obj
        let console = x?[kCGSessionOnConsoleKey as String] as? Bool ?? false
        let locked = x?["CGSSessionScreenIsLocked"] as? Bool ?? false
        return (console, locked)
    }
    func session() -> Obj {
        let (console, locked) = consoleState()
        return [
            "onConsole": console, "locked": locked, "passwordLockEnabled": lockOn(),
            "syntheticInput": console && !locked,
        ]
    }
    func displayPower() {
        guard darkEnabled else { return }
        if lockOn() {
            releasePower()
            return
        }
        if assertion == 0 {
            _ = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "vcud dark-but-awake" as CFString, &assertion)
        }
        let idle = hidIdle()
        let display = CGGetOnlineDisplayList(0, nil, nil)
        _ = display
        let bid = builtinDisplay()
        if idle < 1.5, dark {
            setBrightness(bid, savedBrightness)
            dark = false
        }
        if idle >= DockHomePolicy.idleThreshold, !dark {
            let v = getBrightness(bid)
            if v > 0.01 { savedBrightness = v }
            setBrightness(bid, 0)
            dark = true
        }
    }
    func releasePower() {
        if assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
        if dark {
            setBrightness(builtinDisplay(), savedBrightness)
            dark = false
        }
    }
    func checkKill() {
        if Foundation.FileManager().fileExists(atPath: base.appendingPathComponent("KILL").path) {
            kill()
        }
    }
    func kill() {
        killed = true
        releasePower()
        for id in wakeAssertions { IOPMAssertionRelease(id) }
        wakeAssertions.removeAll()
        VCUDisplayRelease()
        virtualReady = false
    }
    func ensureDisplay() {
        if !virtualReady || VCUDisplayIsOnline() == false {
            virtualReady = VCUDisplayCreate(1920, 1080, nil)
            if virtualReady { _ = try? dockHome(trigger: "display-created") }
        }
    }

    func dockListFrame() -> CGRect? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let children = attr(app, kAXChildrenAttribute) as? [AXUIElement],
              let list = children.first(where: { attr($0, kAXRoleAttribute) as? String == kAXListRole })
        else { return nil }
        let geometry = attributes(list, [kAXPositionAttribute, kAXSizeAttribute])
        var position = CGPoint.zero
        var size = CGSize.zero
        guard let p = geometry[kAXPositionAttribute], CFGetTypeID(p as CFTypeRef) == AXValueGetTypeID(),
              let s = geometry[kAXSizeAttribute], CFGetTypeID(s as CFTypeRef) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &position),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    func dockLocation() -> DockLocation {
        if let frame = dockListFrame() {
            if frame.isEmpty { return .autohide }
            var count: UInt32 = 0
            if CGGetDisplaysWithRect(frame, 0, nil, &count) == .success {
                if count == 0 { return .autohide }
                var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
                if CGGetDisplaysWithRect(frame, UInt32(ids.count), &ids, &count) == .success {
                    let displays = Dictionary(uniqueKeysWithValues: ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) })
                    return DockLocation.location(of: frame, on: displays)
                }
            }
        }
        return dockWindowDisplay().map { .visible($0) } ?? .unknown
    }

    func dockWindowDisplay() -> CGDirectDisplayID? {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [Obj]
        else { return nil }
        let level = CGWindowLevelForKey(.dockWindow)
        let bars = windows.compactMap { window -> CGRect? in
            guard window[kCGWindowOwnerName as String] as? String == "Dock",
                  window[kCGWindowLayer as String] as? Int32 == level,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
        let displays = Dictionary(uniqueKeysWithValues: ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) })
        return DockLocation.display(for: bars, on: displays)
    }

    func dockStatus() -> Obj {
        switch dockLocation() {
        case .visible(let id): return ["display": id, "onMain": id == CGMainDisplayID()]
        case .autohide: return ["display": NSNull(), "onMain": NSNull(), "reason": "autohide"]
        case .unknown: return ["display": NSNull(), "onMain": NSNull()]
        }
    }

    func dockInputSafe() -> Bool {
        let console = consoleState()
        let killFile = base.appendingPathComponent("KILL")
        return !stopRequested && !killed && !FileManager.default.fileExists(atPath: killFile.path)
            && DockHomePolicy.permitsInput(idle: hidIdle(), unlockedConsole: console.onConsole && !console.locked)
    }

    func dockHome(trigger: String) throws -> Obj {
        guard dockOnMain else { return ["status": "disabled"] }
        let now = ProcessInfo.processInfo.systemUptime
        guard DockHomePolicy.canAttempt(now: now, lastAttempt: lastDockAttempt) else {
            return ["status": "rateLimited"]
        }
        guard hidIdle() >= DockHomePolicy.idleThreshold else { return ["status": "active"] }
        try requirePosting()
        guard case .visible(let current) = dockLocation() else { return ["status": "unknown"] }
        let main = CGMainDisplayID()
        guard current != main else { return ["status": "alreadyHome"] }
        guard virtualReady, current == VCUDisplayID() else { return ["status": "otherDisplay"] }
        let bounds = CGDisplayBounds(main)
        guard !bounds.isEmpty, let original = CGEvent(source: nil)?.location,
              let source = CGEventSource(stateID: .privateState) else { throw fail("Cursor unavailable") }
        let edge = CGPoint(x: bounds.midX, y: bounds.maxY - 1)
        source.localEventsSuppressionInterval = 0

        // Reserve the attempt before the first warp, including across daemon restarts.
        try Data().write(to: dockAttemptFile, options: .atomic)
        let start = ProcessInfo.processInfo.systemUptime
        lastDockAttempt = start
        var outcome = "interrupted"
        defer {
            audit.write(client: "vcud:\(trigger)", method: "dockHome", params: [:], result: outcome,
                        ms: (ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        guard dockInputSafe() else { return ["status": outcome] }
        guard CGWarpMouseCursorPosition(edge) == .success else {
            outcome = "warpFailed"
            throw fail("Cursor warp failed")
        }
        for _ in 0..<6 {
            guard dockInputSafe(), CGMainDisplayID() == main, CGDisplayBounds(main) == bounds else {
                return ["status": outcome]
            }
            guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                      mouseCursorPosition: edge, mouseButton: .left) else { break }
            event.setIntegerValueField(.mouseEventDeltaY, value: 4)
            event.post(tap: .cgSessionEventTap)
            usleep(100_000)
        }
        outcome = dockLocation() == .visible(main) ? "moved" : "unconfirmed"
        // New physical input or a lock takes precedence over restoring a stale position.
        guard dockInputSafe() else {
            outcome = "interrupted"
            return ["status": outcome]
        }
        guard CGWarpMouseCursorPosition(original) == .success else {
            outcome = "restoreFailed"
            throw fail("Cursor restore failed")
        }
        return ["status": outcome]
    }
    /// `panel:<bundle id>` names the out-of-process open/save panel service of an allowed host app.
    /// Since macOS 14 a host's NSSavePanel runs in its own XPC process, one per host
    /// ("Open and Save Panel Service (Google Chrome)"); keys posted to the host's pid never reach it.
    static let panelServiceID = "com.apple.appkit.xpc.openAndSavePanelService"
    @MainActor func app(_ id: String) throws -> NSRunningApplication {
        if id.hasPrefix("panel:") {
            let host = try app(String(id.dropFirst("panel:".count)))
            return try panelService(for: host)
        }
        guard allowed.contains(id) else { throw fail("App is not on the allowedApps list") }
        guard let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == id })
        else { throw fail("App is not running") }
        return a
    }
    @MainActor func panelService(for host: NSRunningApplication) throws -> NSRunningApplication {
        let suffix = "(\(host.localizedName ?? ""))"
        let services = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == Self.panelServiceID && ($0.localizedName ?? "").hasSuffix(suffix)
        }
        guard let newest = services.max(by: { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) })
        else { throw fail("No open/save panel is open for \(host.localizedName ?? "the app")") }
        return newest
    }
    func root(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 1)
        _ = AXUIElementSetAttributeValue(e, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(e, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return e
    }
    func attr(_ e: AXUIElement, _ k: String) -> Any? {
        var v: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(e, k as CFString, &v)
        return v
    }
    struct Node {
        let e: AXUIElement
        let parent: Int
        let role: String
        var label: String
        // Editable nodes use a value-independent label to validate their handles.
        var identityLabel: String
        var labelDepth = 0
        let details: Obj
        var fields: Obj { details.merging(["role": role, "label": label]) { _, new in new } }
    }

    func attributes(_ element: AXUIElement, _ keys: [String]) -> Obj {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &raw) == .success,
              let values = raw as? [Any] else { return [:] }
        // Unsupported attributes are returned as AXValue instances of type axError.
        return Dictionary(uniqueKeysWithValues: zip(keys, values))
    }

    func walk(_ pid: pid_t, under: AXUIElement? = nil, limit: Int = 5000, maxDepth: Int = .max) -> [Node] {
        let rt = under ?? root(pid)
        var queue: [(AXUIElement, Int, Int)] = [(rt, -1, 0)]
        var seen: Set<AXUIElement> = [rt]
        var nodes: [Node] = []
        let keys = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue",
                    "AXHelp", "AXTitleUIElement", "AXIdentifier", "AXDOMIdentifier", "AXDOMClassList",
                    "AXRoleDescription", "AXEnabled", "AXFocused", "AXHidden", "AXMinimized", "AXPosition", "AXSize"]
        while nodes.count < queue.count {
            let i = nodes.count
            let (e, parent, depth) = queue[i]
            var attrs = attributes(e, keys)
            let role = attrs["AXRole"] as? String ?? "unknown"
            let subrole = attrs["AXSubrole"] as? String
            if role != "unknown" && role != "AXSecureTextField" && subrole != "AXSecureTextField" {
                attrs["AXValue"] = attr(e, kAXValueAttribute) as? String
            }
            if let title = attrs["AXTitleUIElement"], CFGetTypeID(title as CFTypeRef) == AXUIElementGetTypeID() {
                attrs["relatedTitle"] = attr(title as! AXUIElement, kAXTitleAttribute) as? String
            }
            let label = AccessibleLabel.own(attrs)
            var pos = CGPoint.zero
            var size = CGSize.zero
            if let v = attrs["AXPosition"], CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() {
                _ = AXValueGetValue(v as! AXValue, .cgPoint, &pos)
            }
            if let v = attrs["AXSize"], CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() {
                _ = AXValueGetValue(v as! AXValue, .cgSize, &size)
            }
            var details: Obj = ["frame": ["x": pos.x, "y": pos.y, "width": size.width, "height": size.height]]
            details["roleDescription"] = attrs["AXRoleDescription"] as? String
            details["subrole"] = subrole
            details["identifier"] = attrs["AXIdentifier"] as? String
            details["domIdentifier"] = attrs["AXDOMIdentifier"] as? String
            details["domClassList"] = attrs["AXDOMClassList"] as? [String]
            details["enabled"] = attrs["AXEnabled"] as? Bool
            details["focused"] = attrs["AXFocused"] as? Bool
            details["hidden"] = attrs["AXHidden"] as? Bool
            details["minimized"] = attrs["AXMinimized"] as? Bool
            var identity = label
            if ["AXTextArea", "AXTextField", "AXComboBox"].contains(role) {
                attrs.removeValue(forKey: "AXValue")
                identity = AccessibleLabel.own(attrs)
            }
            nodes.append(Node(e: e, parent: parent, role: role, label: label, identityLabel: identity, details: details))
            guard depth < maxDepth, queue.count < limit else { continue }
            var kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if role == "AXApplication" { kids += attr(e, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
            for child in kids {
                if queue.count >= limit { break }
                if seen.insert(child).inserted { queue.append((child, i, depth + 1)) }
            }
        }
        let descendantLabels = AccessibleLabel.descendantLabels(nodes.map { ($0.role, $0.label, $0.parent) })
        for (index, label) in descendantLabels {
            nodes[index].label = label
            nodes[index].identityLabel = label
            nodes[index].labelDepth = 3
        }
        return nodes
    }

    func remember(_ n: Node, pid: pid_t) -> String {
        if handleOrder.count >= 8192 {
            for id in handleOrder.prefix(1024) { handles.removeValue(forKey: id) }
            handleOrder.removeFirst(1024)
        }
        let id = UUID().uuidString
        handles[id] = Handle(pid: pid, element: n.e, role: n.role, label: n.identityLabel, labelDepth: n.labelDepth)
        handleOrder.append(id)
        return id
    }

    func resolve(_ h: String, pid: pid_t, verifyLabel: Bool = true) throws -> AXUIElement {
        guard let saved = handles[h], saved.pid == pid,
              attr(saved.element, kAXRoleAttribute) as? String == saved.role else {
            throw fail("Locator expired; call find again")
        }
        // A retained Electron element may still answer attribute requests after detachment.
        var element = saved.element
        var seen: Set<AXUIElement> = []
        let appElement = AXUIElementCreateApplication(pid)
        while !CFEqual(element, appElement) {
            guard seen.insert(element).inserted, let parent = attr(element, kAXParentAttribute),
                  CFGetTypeID(parent as CFTypeRef) == AXUIElementGetTypeID() else {
                throw fail("Locator detached; call find again")
            }
            element = parent as! AXUIElement
        }
        // Editable controls can acquire a different AXValue-derived label after typing.
        if verifyLabel {
            let current = walk(pid, under: saved.element, limit: 1000, maxDepth: saved.labelDepth).first
            guard current?.identityLabel == saved.label else { throw fail("Locator label changed; call find again") }
        }
        return saved.element
    }

    func locator(_ n: Node, _ nodes: [Node], app: String, pid: pid_t, window: String) -> Obj {
        var path = [String]()
        var p = nodes.firstIndex(where: { $0.e == n.e }) ?? 0
        var guardCount = 0
        while p >= 0 && guardCount < 100 {
            path.append(nodes[p].role)
            p = nodes[p].parent
            guardCount += 1
        }
        path.reverse()
        return n.fields.merging([
            "handle": remember(n, pid: pid), "app": app, "pid": pid, "windowTitle": window,
            "pathOfRoles": path,
        ]) { _, new in new }
    }
    @MainActor func call(_ method: String, _ p: Obj) async throws -> Any {
        checkKill()
        if killed && method != "status" { throw fail("Daemon is in kill state") }
        switch method {
        case "kill":
            kill()
            return ["status": "killed"]
        case "status":
            return [
                "supportsPressKey": true, "running": running, "killed": killed, "session": session(), "darkButAwake": darkEnabled,
                "agentDisplay": virtualReady ? Int(VCUDisplayID()) : 0,
                "dock": dockStatus(),
                "allowedApps": Array(allowed).sorted(),
                "permissions": [
                    "accessibility": AXIsProcessTrusted(),
                    "screenRecording": CGPreflightScreenCaptureAccess(),
                    "postEvents": CGPreflightPostEventAccess(),
                ],
            ]
        case "dockHome":
            return try dockHome(trigger: "manual")
        case "apps":
            return NSWorkspace.shared.runningApplications.compactMap { a -> Obj? in
                guard let id = a.bundleIdentifier, allowed.contains(id) else { return nil }
                return ["app": id, "pid": a.processIdentifier, "name": a.localizedName ?? ""]
            }
        case "windows":
            let id = try required(p, "app")
            let a = try app(id)
            return try windowRows(a.processIdentifier)
        case "find":
            let id = try required(p, "app")
            let role = try required(p, "role")
            let label = try p["label"].map { _ in try required(p, "label") } ?? ""
            let identifier = try p["identifier"].map { _ in try required(p, "identifier") }
            let domClass = try p["domClass"].map { _ in try required(p, "domClass") }
            let a = try app(id)
            let nodes = walk(a.processIdentifier)
            let matches = nodes.filter { node in
                let ids = [node.details["identifier"] as? String, node.details["domIdentifier"] as? String]
                let classes = node.details["domClassList"] as? [String] ?? []
                return node.role == role && (label.isEmpty || node.label.localizedCaseInsensitiveContains(label))
                    && (identifier.map { ids.contains($0) } ?? true)
                    && (domClass.map { classes.contains($0) } ?? true)
            }
            let nth = p["nth"] as? Int ?? 0
            guard matches.indices.contains(nth) else { throw fail("No matching element") }
            let winElement = attr(root(a.processIdentifier), kAXMainWindowAttribute).map {
                $0 as! AXUIElement
            }
            let win = winElement.flatMap { attr($0, kAXTitleAttribute) as? String } ?? ""
            return locator(matches[nth], nodes, app: id, pid: a.processIdentifier, window: win)
        case "snapshot":
            let id = try required(p, "app")
            let a = try app(id)
            let max = min(1000, max(1, p["maxNodes"] as? Int ?? 200))
            let filter = Set(p["roles"] as? [String] ?? [])
            let depth = try integer(p, "maxDepth", default: .max, range: 0...Int.max)
            let under = try p["under"].map { _ in try resolve(required(p, "under"), pid: a.processIdentifier, verifyLabel: false) }
            let ns = walk(a.processIdentifier, under: under, limit: max, maxDepth: depth)
            return ns.enumerated().compactMap { i, n -> Obj? in
                if !filter.isEmpty && !filter.contains(n.role) { return nil }
                return n.fields.merging(["index": i, "parent": n.parent, "handle": remember(n, pid: a.processIdentifier)]) { _, new in new }
            }
        case "pressKey":
            let a = try app(required(p, "app"))
            guard let code = try KeyName.code(required(p, "key")) else { throw fail("Unsupported key") }
            let count = try integer(p, "repeat", default: 1, range: 1...20)
            guard let names = (p["modifiers"] ?? []) as? [String] else { throw fail("Expected modifiers array") }
            let modifiers: [String: CGEventFlags] = ["cmd": .maskCommand, "shift": .maskShift,
                                                     "option": .maskAlternate, "control": .maskControl]
            var flags = CGEventFlags()
            for name in names {
                guard let modifier = modifiers[name] else { throw fail("Unsupported modifier") }
                flags.insert(modifier)
            }
            let target = try p["handle"].map { _ in try resolve(required(p, "handle"), pid: a.processIdentifier) }
            for _ in 0..<count {
                if let target, attr(target, kAXFocusedAttribute) as? Bool != true {
                    throw fail("Key target lost focus")
                }
                try postKey(code, flags, pid: a.processIdentifier)
            }
            return ["status": "posted"]
        case "saveDialog":
            return try await saveDialog(p)
        case "press", "focus", "setValue", "readValue", "clearText", "typeText":
            return try await action(method, p)
        case "moveToAgentDisplay", "moveBack":
            let id = try required(p, "app")
            let title = try required(p, "windowTitle")
            let a = try app(id)
            ensureDisplay()
            let n = walk(a.processIdentifier).first { $0.role == "AXWindow" && $0.label == title }
            guard let n else { throw fail("Window not found") }
            let key = "\(id)|\(title)"
            var destination = CGPoint.zero
            if method == "moveBack" {
                guard let old = originalPositions.removeValue(forKey: key) else {
                    throw fail("No saved original position; move window to agent display first")
                }
                destination = old
            } else {
                if let v = attr(n.e, kAXPositionAttribute) {
                    _ = AXValueGetValue(v as! AXValue, .cgPoint, &destination)
                }
                if originalPositions[key] == nil { originalPositions[key] = destination }
                destination.x = CGFloat(CGDisplayBounds(VCUDisplayID()).origin.x) + 40
                destination.y = 40
            }
            let code = AXUIElementSetAttributeValue(
                n.e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &destination)!)
            guard code == .success else { throw fail("AXPosition error \(code.rawValue)") }
            return ["status": "ok", "x": destination.x, "y": destination.y]
        case "captureWindow":
            let aid = try required(p, "app")
            let title = try required(p, "windowTitle")
            let a = try app(aid)
            return await captureWindow(a.processIdentifier, title: title)
        case "captureAgentDisplay":
            ensureDisplay()
            return await captureDisplay(VCUDisplayID())
        case "wakeForAction":
            guard !lockOn() else { throw fail("Password screen lock is enabled; wake refused") }
            let sec = min(60, max(1, p["seconds"] as? Int ?? 5))
            var aid: IOPMAssertionID = 0
            let c = IOPMAssertionDeclareUserActivity(
                "vcud requested action" as CFString, kIOPMUserActiveLocal, &aid)
            if c == kIOReturnSuccess {
                wakeAssertions.insert(aid)
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(sec))
                    if self.wakeAssertions.remove(aid) != nil { IOPMAssertionRelease(aid) }
                }
            }
            return ["status": c == kIOReturnSuccess ? "ok" : "error", "seconds": sec]
        default: throw fail("Unknown method")
        }
    }
    /// Answer the host app's open Save panel: go to `directory`, name the file `filename`, press Save.
    /// The panel UI is read and set through the host's AX tree (the service mirrors it there);
    /// the one keystroke (Cmd-Shift-G, then Return in Go to Folder) goes to the panel service's pid.
    /// Params: app, directory (absolute, must exist unless createDirectory), filename,
    /// overwrite (default false), waitForFile seconds (default 0 = do not wait; downloads finish later),
    /// extension ("keep" = keep the typed extension, default; "native" = take the panel's standard one) answers the
    /// "You have used the extension …" sheet, convert (a format such as "png") rewrites the saved bytes into that
    /// format when the final name has its extension but the bytes are another format (needs waitForFile).
    /// Any failure once a panel is found cancels the panel (and its sheets): a forgotten panel blocks later downloads.
    @MainActor func saveDialog(_ p: Obj) async throws -> Any {
        let hostID = try required(p, "app")
        let host = try app(hostID)
        let pid = host.processIdentifier
        // Walk only the panel sheet: a full Chrome tree (web content) is thousands of nodes.
        guard let sheet = walk(pid, limit: 3000, maxDepth: 4).first(where: { $0.details["identifier"] as? String == "save-panel" })?.e
        else { throw fail("No Save panel is open in \(host.localizedName ?? hostID)") }
        do {
            return try await saveDialog(p, host: host, sheet: sheet)
        } catch {
            // A failure after Save (waiting for the file, convert) finds the panel gone: the file may be on disk.
            if panelGone(pid, sheet: sheet) { throw fail("\(error.localizedDescription); Save panel already closed") }
            let cancelled = await cancelPanel(pid, sheet: sheet, service: try? panelService(for: host))
            throw fail("\(error.localizedDescription); Save panel \(cancelled ? "cancelled" : "could NOT be cancelled")")
        }
    }
    @MainActor func panelGone(_ pid: pid_t, sheet: AXUIElement) -> Bool {
        attr(sheet, kAXRoleAttribute) == nil
            || !walk(pid, under: sheet, limit: 1500).contains { $0.details["identifier"] as? String == "saveAsNameTextField" }
    }
    /// Cancels a confirmation sheet inside the Save panel: its AXCancelButton, else a button labelled Cancel (or the
    /// extension sheet's Cancel identifier), else Escape to the panel service. Never a button picked by position.
    @MainActor func cancelAlert(_ pid: pid_t, _ alert: Node, service: NSRunningApplication?) {
        if let c = attr(alert.e, kAXCancelButtonAttribute), CFGetTypeID(c as CFTypeRef) == AXUIElementGetTypeID() {
            _ = AXUIElementPerformAction(c as! AXUIElement, kAXPressAction as CFString)
            return
        }
        let buttons = walk(pid, under: alert.e, limit: 50).filter { $0.role == "AXButton" }
        let options = buttons.map { ExtensionAlert.Button(identifier: $0.details["identifier"] as? String ?? "", label: $0.label) }
        if let pick = SheetCancel.choose(sheetIdentifier: alert.details["identifier"] as? String, buttons: options),
           let button = buttons.first(where: { ($0.details["identifier"] as? String ?? "") == pick.identifier && $0.label == pick.label }) {
            _ = AXUIElementPerformAction(button.e, kAXPressAction as CFString)
        } else if let service {
            try? postKey(CGKeyCode(KeyName.code("escape")!), [], pid: service.processIdentifier)
        }
    }
    /// Dismisses any confirmation sheet inside the Save panel, then presses the panel's Cancel. True when it is gone.
    /// Time-bounded: a dismissed sheet keeps answering while it slides away, so it may be seen (and cancelled) more than once.
    @MainActor func cancelPanel(_ pid: pid_t, sheet: AXUIElement, service: NSRunningApplication?) async -> Bool {
        let until = Date().addingTimeInterval(6)
        while Date() < until {
            if attr(sheet, kAXRoleAttribute) == nil { return true }
            let nodes = walk(pid, under: sheet, limit: 1500)
            if !nodes.contains(where: { $0.details["identifier"] as? String == "saveAsNameTextField" }) { return true }
            if let alert = nodes.first(where: { $0.role == "AXSheet" }) {
                cancelAlert(pid, alert, service: service)
                try? await Task.sleep(for: .milliseconds(400))
                continue
            }
            let cancel = (attr(sheet, kAXCancelButtonAttribute)).flatMap { c -> AXUIElement? in
                CFGetTypeID(c as CFTypeRef) == AXUIElementGetTypeID() ? (c as! AXUIElement) : nil
            } ?? nodes.first(where: { $0.details["identifier"] as? String == "CancelButton" })?.e
            // The panel still shows its name field: without its Cancel button it is not cancelled.
            guard let cancel else { try? await Task.sleep(for: .milliseconds(300)); continue }
            _ = AXUIElementPerformAction(cancel, kAXPressAction as CFString)
            if await waitGone(pid, "saveAsNameTextField", 3, under: sheet) { return true }
        }
        return panelGone(pid, sheet: sheet)
    }
    static let replaceLabels: Set<String> = ["Replace", "置き換える", "置き換え"]
    @MainActor func saveDialog(_ p: Obj, host: NSRunningApplication, sheet: AXUIElement) async throws -> Any {
        let hostID = try required(p, "app")
        let directory = (try required(p, "directory") as NSString).expandingTildeInPath
        let filename = try required(p, "filename")
        let overwrite = p["overwrite"] as? Bool ?? false
        let wait = Double(p["waitForFile"] as? Int ?? 0)
        guard let policy = ExtensionAlert.Policy(rawValue: p["extension"] as? String ?? "keep") else {
            throw fail("extension must be keep or native") }
        let convert = try (p["convert"] as? String).map { s -> String in
            guard let f = FileFormat.format(named: s), ["png", "jpeg", "tiff", "heic", "bmp", "gif"].contains(f) else {
                throw fail("convert must be png, jpeg, tiff, heic, bmp or gif") }
            return f
        }
        if convert != nil && wait <= 0 { throw fail("convert needs waitForFile") }
        guard directory.hasPrefix("/") else { throw fail("directory must be absolute") }
        guard !filename.isEmpty, !filename.contains("/"), filename != ".", filename != ".." else {
            throw fail("filename must be a plain name") }
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: directory, isDirectory: &isDir) {
            guard p["createDirectory"] as? Bool == true else { throw fail("directory does not exist") }
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } else if !isDir.boolValue { throw fail("directory is a file") }
        func path(_ name: String) -> String { (directory as NSString).appendingPathComponent(name) }
        if FileManager.default.fileExists(atPath: path(filename)) && !overwrite { throw fail("file exists; pass overwrite") }
        let service = try panelService(for: host)
        let pid = host.processIdentifier
        // A saved file is recognised by a new inode or modification time: Chrome renames its .crdownload over the
        // target at the end, and the file keeps the time the download started (the click), not the time it is saved.
        func stamp(_ path: String) -> [AnyHashable]? {
            guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            return [a[.systemFileNumber] as? Int ?? -1, (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0]
        }

        func node(_ test: (Node) -> Bool, timeout: Double = 0) async -> AXUIElement? {
            let until = Date().addingTimeInterval(timeout)
            repeat {
                if let n = walk(pid, under: sheet, limit: 1500).first(where: test) { return n.e }
                try? await Task.sleep(for: .milliseconds(150))
            } while Date() < until
            return nil
        }
        func id(_ name: String) -> (Node) -> Bool { { $0.details["identifier"] as? String == name } }
        func setChecked(_ e: AXUIElement, _ s: String) throws {
            let c = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, s as CFString)
            guard c == .success, attr(e, kAXValueAttribute) as? String == s else { throw fail("Could not set \(s)") }
        }

        guard let name = await node(id("saveAsNameTextField"), timeout: 2) else {
            throw fail("No Save panel is open in \(host.localizedName ?? hostID)") }
        // A confirmation sheet (Replace, extension) left over from an earlier attempt blocks Go to Folder: cancel it first.
        if let stale = walk(pid, under: sheet, limit: 1500).first(where: { $0.role == "AXSheet" }) {
            cancelAlert(pid, stale, service: service)
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Go to Folder: Cmd-Shift-G to the service (the host would treat it as Find Previous).
        try focusElement(name)
        try postKey(CGKeyCode(KeyName.code("g")!), [.maskCommand, .maskShift], pid: service.processIdentifier)
        guard let pathField = await node(id("PathTextField"), timeout: 3) else { throw fail("Go to Folder did not open") }
        try setChecked(pathField, directory.hasSuffix("/") ? directory : directory + "/")
        try postKey(CGKeyCode(KeyName.code("return")!), [], pid: service.processIdentifier)
        guard await waitGone(pid, "GoToWindow", 3, under: sheet) else { throw fail("Go to Folder did not close") }
        // The Where popup shows the folder's display name; check it before saving.
        let wantName = FileManager.default.displayName(atPath: directory)
        if let popup = await node(id("where popup"), timeout: 1) {
            let shown = attr(popup, kAXValueAttribute) as? String ?? ""
            guard shown == wantName || shown == (directory as NSString).lastPathComponent else {
                throw fail("Panel is in \"\(shown)\", not \(directory)") }
        }
        guard let nameField = await node(id("saveAsNameTextField")) else { throw fail("Save panel closed early") }
        try setChecked(nameField, filename)
        guard let ok = await node(id("OKButton")) else { throw fail("Save button not found") }
        var finalName = filename
        var before = stamp(path(filename))
        // A name without an extension gets the panel's standard one appended without a sheet ("report" → "report.jpg"):
        // remember the stamps of the candidates so the saved one can be found afterwards.
        let bareName = FileFormat.pathExtension(filename).isEmpty
        func candidates() -> [String: [AnyHashable]] {
            guard bareName, let items = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [:] }
            var r: [String: [AnyHashable]] = [:]
            for n in items where (n as NSString).deletingPathExtension == filename && !n.hasSuffix(".crdownload") {
                if let s = stamp(path(n)) { r[n] = s }
            }
            return r
        }
        let candidatesBefore = candidates()
        // AXPress reports cannotComplete when the press opens a modal sheet; judge by the result instead.
        let pressCode = AXUIElementPerformAction(ok, kAXPressAction as CFString)
        // Answer the sheets Save can raise, in the order the panel shows them: the extension sheet
        // ("You have used the extension .png … standard extension is .jpg"), then Replace for an existing file.
        var extensionResult: Obj?
        var replaced = false
        var closed = false
        let until = Date().addingTimeInterval(8)
        while Date() < until {
            if attr(sheet, kAXRoleAttribute) == nil { closed = true; break }
            let nodes = walk(pid, under: sheet, limit: 1500)
            if !nodes.contains(where: id("saveAsNameTextField")) { closed = true; break }
            if let alert = nodes.first(where: { $0.role == "AXSheet" }) {
                let buttons = walk(pid, under: alert.e, limit: 50).filter { $0.role == "AXButton" }
                let isExtension = alert.details["identifier"] as? String == ExtensionAlert.identifier
                let replace = buttons.first(where: { Self.replaceLabels.contains($0.label) })
                if (isExtension && extensionResult != nil) || (replace != nil && replaced) {
                    // Already answered; the sheet is still closing.
                    try? await Task.sleep(for: .milliseconds(150))
                    continue
                }
                if isExtension {
                    let options = buttons.map { ExtensionAlert.Button(identifier: $0.details["identifier"] as? String ?? "", label: $0.label) }
                    guard let choice = ExtensionAlert.choose(policy, filename: filename, buttons: options),
                          let button = buttons.first(where: { ($0.details["identifier"] as? String ?? "") == choice.button.identifier && $0.label == choice.button.label })
                    else { throw fail("Unrecognised extension sheet: \(options.map(\.label))") }
                    finalName = ExtensionAlert.finalName(filename, chosenExtension: choice.chosenExtension)
                    if finalName != filename {
                        if FileManager.default.fileExists(atPath: path(finalName)) && !overwrite {
                            throw fail("file exists: \(finalName); pass overwrite") }
                        before = stamp(path(finalName))
                    }
                    extensionResult = ["policy": policy.rawValue, "chosen": button.label,
                                       "chosenExtension": choice.chosenExtension,
                                       "standardExtension": choice.standardExtension as Any]
                    _ = AXUIElementPerformAction(button.e, kAXPressAction as CFString)
                } else if let replace {
                    guard overwrite else { throw fail("file exists: \(finalName); pass overwrite") }
                    replaced = true
                    _ = AXUIElementPerformAction(replace.e, kAXPressAction as CFString)
                } else {
                    let texts = walk(pid, under: alert.e, limit: 50).filter { $0.role == "AXStaticText" }.map(\.label)
                    throw fail("Unexpected sheet in the Save panel: \(texts) \(buttons.map(\.label))")
                }
                try? await Task.sleep(for: .milliseconds(300))
                continue
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard closed else { throw fail("Save panel did not close (AXPress \(pressCode.rawValue))") }
        if bareName && extensionResult == nil && wait > 0 {
            // Find which of `<filename>`, `<filename>.<ext>` the panel wrote: the first new or changed one.
            let resolveUntil = Date().addingTimeInterval(min(wait, 600))
            while Date() < resolveUntil {
                if let n = candidates().first(where: { candidatesBefore[$0.key] != $0.value })?.key {
                    if n != finalName { finalName = n; before = candidatesBefore[n] }
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let target = path(finalName)
        var result: Obj = ["status": "saved", "path": target, "name": finalName, "replaced": replaced,
                           "extensionSheet": extensionResult ?? NSNull()]
        if wait > 0 {
            let waitUntil = Date().addingTimeInterval(min(wait, 600))
            // A replaced file counts only once its inode or modification time changes.
            // Chrome writes `<name>.crdownload` and renames it at the end; wait while it is still there too.
            func pending() -> Bool { FileManager.default.fileExists(atPath: target + ".crdownload") }
            while Date() < waitUntil, stamp(target) == nil || stamp(target) == before || pending() {
                try? await Task.sleep(for: .milliseconds(250))
            }
            let fresh = stamp(target).map { $0 != before } == true && !pending()
            result["exists"] = fresh
            result["bytes"] = ((try? FileManager.default.attributesOfItem(atPath: target)[.size] as? Int) ?? nil) ?? 0
            if fresh {
                var format = sniff(target)
                if let convert, !FileFormat.nameMatches(finalName, format: format),
                   FileFormat.nameMatches(finalName, format: convert), format != nil {
                    try await Self.convertImage(target, to: convert)
                    result["convertedFrom"] = format
                    format = sniff(target)
                    result["bytes"] = ((try? FileManager.default.attributesOfItem(atPath: target)[.size] as? Int) ?? nil) ?? 0
                }
                result["format"] = format ?? NSNull()
                let matches = FileFormat.nameMatches(finalName, format: format)
                result["formatMatchesName"] = matches
                if !matches {
                    result["warning"] = "name/format mismatch: \(finalName) holds \(format?.uppercased() ?? "unknown") data"
                        + (convert == nil ? " (pass convert to rewrite it)" : " (convert \(convert!) does not apply to this name)")
                }
            }
        }
        return result
    }
    func sniff(_ path: String) -> String? { Self.sniff(path) }
    static func sniff(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        return FileFormat.sniff((try? h.read(upToCount: FileFormat.sniffLength)) ?? Data())
    }
    /// Rewrites the image at `path` in `format` with sips (bundled with macOS), through a temp file and an atomic replace.
    /// sips runs off the main actor: a large image takes seconds, and the daemon serves other requests meanwhile.
    static func convertImage(_ path: String, to format: String) async throws {
        let dir = (path as NSString).deletingLastPathComponent
        let tmp = (dir as NSString).appendingPathComponent(".vcu-convert-\(UUID().uuidString).\(FileFormat.extensions[format]![0])")
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let status = try await Task.detached { () throws -> Int32 in
            let sips = Process()
            sips.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
            sips.arguments = ["-s", "format", format, path, "--out", tmp]
            sips.standardOutput = FileHandle.nullDevice
            sips.standardError = FileHandle.nullDevice
            try sips.run()
            sips.waitUntilExit()
            return sips.terminationStatus
        }.value
        guard status == 0, sniff(tmp) == format else { throw fail("Could not convert the saved file to \(format)") }
        _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmp))
    }
    @MainActor func waitGone(_ pid: pid_t, _ identifier: String, _ timeout: Double, under: AXUIElement) async -> Bool {
        let until = Date().addingTimeInterval(timeout)
        repeat {
            // A closed sheet stops answering (role nil) or no longer holds the element.
            if attr(under, kAXRoleAttribute) == nil { return true }
            if !walk(pid, under: under, limit: 1500).contains(where: { $0.details["identifier"] as? String == identifier }) { return true }
            try? await Task.sleep(for: .milliseconds(150))
        } while Date() < until
        return false
    }
    func required(_ p: Obj, _ k: String) throws -> String {
        guard let s = p[k] as? String else { throw fail("Missing string parameter \(k)") }
        return s
    }
    func windowRows(_ pid: pid_t) throws -> [Obj] {
        guard let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [Obj] else {
            return []
        }
        return all.compactMap { r in
            guard (r[kCGWindowOwnerPID as String] as? Int32) == pid else { return nil }
            let title = r[kCGWindowName as String] as? String ?? ""
            let b = r[kCGWindowBounds as String] as? NSDictionary
            let frame = b.flatMap(CGRect.init(dictionaryRepresentation:)) ?? .zero
            let id = r[kCGWindowNumber as String] as? UInt32 ?? 0
            let displays = (0..<16).map { CGDirectDisplayID($0) }
            let display = displays.first { CGDisplayBounds($0).intersects(frame) } ?? 0
            return [
                "title": title, "windowID": id, "displayID": display,
                "bounds": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
            ]
        }
    }
    @MainActor func action(_ method: String, _ p: Obj) async throws -> Any {
        let id = try required(p, "app")
        let h = try required(p, "handle")
        let a = try app(id)
        let pid = a.processIdentifier
        let e = try resolve(h, pid: pid)
        if method == "readValue" { return ["value": try readString(e) ?? ""] }
        if method == "press" {
            if p["ifValue"] != nil {
                guard let condition = p["ifValue"] as? Obj else { throw fail("Invalid ifValue") }
                let field = try resolve(required(condition, "handle"), pid: pid)
                let expected = try required(condition, "equals")
                guard let actual = try readString(field), actual.utf8.elementsEqual(expected.utf8) else {
                    throw fail("Prompt target changed")
                }
            }
            let c = AXUIElementPerformAction(e, kAXPressAction as CFString)
            guard c == .success else { throw fail("AXPress error \(c.rawValue)") }
            return ["status": "ok"]
        }
        if method == "focus" {
            let c = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            guard c == .success else { throw fail("AXFocus error \(c.rawValue)") }
            return ["status": "ok"]
        }
        if method == "setValue" {
            let s = try required(p, "text")
            let c = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, s as CFString)
            let v = attr(e, kAXValueAttribute) as? String ?? ""
            guard c == .success && v == s else { throw fail("setValue read-back mismatch") }
            return ["status": "ok", "value": v]
        }
        try requirePosting()
        let ev = CGEventSource(stateID: .privateState)
        if method == "clearText" {
            let before = attr(e, kAXValueAttribute) as? String ?? ""
            try focusElement(e)
            try postKey(0, .maskCommand, pid: pid)
            try postKey(51, [], pid: pid)
            let (after, settled) = waitForStableValue(e, timeout: 3)
            return [
                "status": "ok", "cleared": settled && after.isEmpty, "valueLength": after.count,
                "changed": after != before,
            ]
        }
        try focusElement(e)
        let s = try required(p, "text")
        for scalar in s.unicodeScalars {
            let str = String(scalar)
            let units = Array(str.utf16)
            let d = CGEvent(keyboardEventSource: ev, virtualKey: 0, keyDown: true)
            let u = CGEvent(keyboardEventSource: ev, virtualKey: 0, keyDown: false)
            d?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            u?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            d?.postToPid(pid)
            usleep(10_000)
            u?.postToPid(pid)
            usleep(10_000)
        }
        let (last, _) = waitForStableValue(e, timeout: 3)
        return ["contains": last.contains(s), "valueLength": last.count]
    }
    func integer(_ params: Obj, _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let raw = params[key] else { return fallback }
        guard CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(), let value = raw as? Int,
              range.contains(value) else { throw fail("Invalid integer parameter \(key)") }
        return value
    }
    func readString(_ e: AXUIElement) throws -> String? {
        guard attr(e, kAXRoleAttribute) as? String != "AXSecureTextField",
              attr(e, kAXSubroleAttribute) as? String != "AXSecureTextField" else {
            throw fail("Secure value unavailable")
        }
        return attr(e, kAXValueAttribute) as? String
    }
    func requirePosting() throws {
        let console = consoleState()
        guard console.onConsole, !console.locked, CGPreflightPostEventAccess() else {
            throw fail("Synthetic input requires unlocked console and Post Events permission")
        }
    }
    func postKey(_ code: CGKeyCode, _ flags: CGEventFlags, pid: pid_t) throws {
        try requirePosting()
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { throw fail("Could not create key event") }
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        usleep(10_000)
        up.postToPid(pid)
    }
    func waitForStableValue(_ e: AXUIElement, timeout: Double) -> (String, Bool) {
        let until = Date().addingTimeInterval(timeout)
        var last = attr(e, kAXValueAttribute) as? String ?? ""
        var stable = Date()
        while Date() < until {
            let v = attr(e, kAXValueAttribute) as? String ?? ""
            if v != last {
                last = v
                stable = Date()
            }
            if Date().timeIntervalSince(stable) >= 0.3 { return (last, true) }
            usleep(50_000)
        }
        return (last, false)
    }
    func focusElement(_ e: AXUIElement) throws {
        let c = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if c != .success { throw fail("Focus failed: \(c.rawValue)") }
    }
    @MainActor func captureDisplay(_ id: CGDirectDisplayID) async -> Obj {
        do {
            guard CGPreflightScreenCaptureAccess() else {
                throw fail("Screen Recording permission unavailable")
            }
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
            guard let d = content.displays.first(where: { $0.displayID == id }) else {
                throw fail("Display not found")
            }
            let filter = SCContentFilter(display: d, excludingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.width = 1920
            cfg.height = 1080
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: cfg)
            let url = base.appendingPathComponent("capture-\(UUID().uuidString).png")
            let data = NSMutableData()
            let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dst, image, nil)
            guard CGImageDestinationFinalize(dst) else { throw fail("PNG encoding failed") }
            try (data as Data).write(to: url, options: .atomic)
            return ["status": "ok", "path": url.path, "width": image.width, "height": image.height]
        } catch { return ["status": "error", "error": error.localizedDescription] }
    }
    @MainActor func captureWindow(_ pid: pid_t, title: String) async -> Obj {
        do {
            guard CGPreflightScreenCaptureAccess() else {
                throw fail("Screen Recording permission unavailable")
            }
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
            guard
                let win = content.windows.first(where: {
                    $0.owningApplication?.processID == pid && $0.title == title
                })
            else { throw fail("Window not found in ScreenCaptureKit") }
            let filter = SCContentFilter(desktopIndependentWindow: win)
            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int(filter.contentRect.width * CGFloat(filter.pointPixelScale)))
            cfg.height = max(1, Int(filter.contentRect.height * CGFloat(filter.pointPixelScale)))
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: cfg)
            let url = base.appendingPathComponent("capture-\(UUID().uuidString).png")
            let data = NSMutableData()
            guard
                let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw fail("PNG encoder unavailable") }
            CGImageDestinationAddImage(dst, image, nil)
            guard CGImageDestinationFinalize(dst) else { throw fail("PNG encoding failed") }
            try (data as Data).write(to: url, options: .atomic)
            return ["status": "ok", "path": url.path, "width": image.width, "height": image.height]
        } catch { return ["status": "error", "error": error.localizedDescription] }
    }
}

func hidIdle() -> Double {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    defer { if svc != 0 { IOObjectRelease(svc) } }
    guard
        let v = IORegistryEntryCreateCFProperty(svc, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
    else { return 0 }
    return v.doubleValue / 1e9
}
func builtinDisplay() -> CGDirectDisplayID {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var n: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? CGMainDisplayID()
}
typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias SetB = @convention(c) (CGDirectDisplayID, Float) -> Int32
nonisolated(unsafe) let displayServices = dlopen(
    "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
func getBrightness(_ id: CGDirectDisplayID) -> Float {
    guard let s = displayServices, let f = dlsym(s, "DisplayServicesGetBrightness") else { return 0 }
    let g = unsafeBitCast(f, to: GetB.self)
    var x: Float = 0
    _ = g(id, &x)
    return x
}
func setBrightness(_ id: CGDirectDisplayID, _ v: Float) {
    guard let s = displayServices, let f = dlsym(s, "DisplayServicesSetBrightness") else { return }
    _ = unsafeBitCast(f, to: SetB.self)(id, v)
}
nonisolated(unsafe) var stopRequested = false

@main struct Daemon {
    @MainActor static func main() async {
        do {
            signal(SIGPIPE, SIG_IGN)
            signal(SIGINT) { _ in stopRequested = true }
            signal(SIGTERM) { _ in stopRequested = true }
            signal(SIGHUP) { _ in stopRequested = true }
            let engine = try Engine()
            let socketPath = engine.base.appendingPathComponent("vcu.sock").path
            unlink(socketPath)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw fail("socket() failed") }
            var (addr, len) = try makeUnixSocketAddress(socketPath)
            let bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
            }
            guard bindResult == 0, listen(fd, 16) == 0 else {
                close(fd)
                throw fail("Cannot bind/listen on socket: \(String(cString:strerror(errno)))")
            }
            chmod(socketPath, 0o600)
            var nextPower = Date()
            var nextDockCheck = Date()
            while !stopRequested {
                if Date() >= nextPower {
                    engine.checkKill()
                    if !engine.killed {
                        engine.displayPower()
                        engine.ensureDisplay()
                        if Date() >= nextDockCheck {
                            _ = try? engine.dockHome(trigger: "idle")
                            nextDockCheck = Date().addingTimeInterval(5)
                        }
                    }
                    nextPower = Date().addingTimeInterval(0.5)
                }
                var readiness = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&readiness, 1, 500) > 0 else { continue }
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    usleep(50_000)
                    continue
                }
                var uid: uid_t = 0
                var gid: gid_t = 0
                #if os(macOS)
                    guard getpeereid(client, &uid, &gid) == 0 && uid == getuid() else {
                        close(client)
                        continue
                    }
                #else
                    close(client)
                    continue
                #endif
                var framer = JSONLineFramer()
                var buf = [UInt8](repeating: 0, count: 65536)
                var shouldClose = false
                while !shouldClose {
                    let n = recv(client, &buf, buf.count, 0)
                    if n <= 0 { break }
                    do {
                        for frame in try framer.append(Data(buf.prefix(n))) {
                            guard let req = try JSONSerialization.jsonObject(with: frame) as? Obj,
                                let id = req["id"]
                            else { continue }
                            let method = req["method"] as? String ?? ""
                            let params = req["params"] as? Obj ?? [:]
                            let t = DispatchTime.now().uptimeNanoseconds
                            var response: Obj = ["jsonrpc": "2.0", "id": id]
                            do {
                                let value = try await engine.call(method, params)
                                response["result"] = value
                                engine.audit.write(
                                    client: "uid:\(uid)", method: method, params: params, result: "ok",
                                    ms: Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                            } catch {
                                response["error"] = ["code": -32000, "message": error.localizedDescription]
                                engine.audit.write(
                                    client: "uid:\(uid)", method: method, params: params, result: "error",
                                    ms: Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                            }
                            let out = jsonLine(response)
                            try out.withUnsafeBytes { bytes in
                                var offset = 0
                                while offset < bytes.count {
                                    let sent = send(client, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                                    if sent < 0 && errno == EINTR { continue }
                                    guard sent > 0 else { throw fail("Client disconnected") }
                                    offset += sent
                                }
                            }
                            if method == "kill" { engine.kill() }
                            if engine.killed { shouldClose = true }
                        }
                    } catch { shouldClose = true }
                }
                close(client)
            }
            engine.releasePower()
            VCUDisplayRelease()
            close(fd)
            unlink(socketPath)
        } catch {
            fputs("vcud: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
