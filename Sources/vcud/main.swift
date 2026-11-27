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
    var handles: [String: (pid_t, AXUIElement, String, String)] = [:]
    var virtualReady = false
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
        } else {
            try? jsonLine(["allowedApps": Array(allowed).sorted(), "darkButAwake": true]).write(
                to: config, options: .atomic)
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
    func session() -> Obj {
        let x = CGSessionCopyCurrentDictionary() as? Obj
        let console = x?[kCGSessionOnConsoleKey as String] as? Bool ?? false
        let locked = x?["CGSSessionScreenIsLocked"] as? Bool ?? false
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
        if idle > 120, !dark {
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
        }
    }
    @MainActor func app(_ id: String) throws -> NSRunningApplication {
        guard allowed.contains(id) else { throw fail("App is not on the allowedApps list") }
        guard let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == id })
        else { throw fail("App is not running") }
        return a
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
    func children(_ e: AXUIElement, _ app: Bool) -> [AXUIElement] {
        var a = (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        if app { a += (attr(e, kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
        return a
    }
    func text(_ e: AXUIElement) -> String {
        let role = attr(e, kAXRoleAttribute) as? String ?? ""
        for k in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if role == "AXSecureTextField" && k == kAXValueAttribute { continue }
            if let s = attr(e, k) as? String { return s }
        }
        return ""
    }
    struct Node {
        let e: AXUIElement
        let parent: Int
        let role: String
        let label: String
        let frame: Obj
    }
    func walk(_ pid: pid_t, limit: Int = 5000) -> [Node] {
        let rt = root(pid)
        var q: [(AXUIElement, Int)] = [(rt, -1)]
        var out = [Node]()
        var seen: Set<AXUIElement> = [rt]
        var i = 0
        while i < q.count && i < limit {
            let (e, p) = q[i]
            let role = attr(e, kAXRoleAttribute) as? String ?? "unknown"
            let label = text(e)
            var pos = CGPoint.zero
            var size = CGSize.zero
            if let v = attr(e, kAXPositionAttribute) {
                _ = AXValueGetValue(v as! AXValue, .cgPoint, &pos)
            }
            if let v = attr(e, kAXSizeAttribute) { _ = AXValueGetValue(v as! AXValue, .cgSize, &size) }
            out.append(
                Node(
                    e: e, parent: p, role: role, label: label,
                    frame: ["x": pos.x, "y": pos.y, "width": size.width, "height": size.height]))
            for c in children(e, i == 0) where seen.insert(c).inserted && q.count < limit {
                q.append((c, i))
            }
            i += 1
        }
        return out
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
        let h = UUID().uuidString
        handles[h] = (pid, n.e, n.role, n.label)
        return [
            "handle": h, "app": app, "pid": pid, "windowTitle": window, "role": n.role, "label": n.label,
            "pathOfRoles": path, "frame": n.frame,
        ]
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
                "running": running, "killed": killed, "session": session(), "darkButAwake": darkEnabled,
                "agentDisplay": virtualReady ? Int(VCUDisplayID()) : 0,
                "allowedApps": Array(allowed).sorted(),
                "permissions": [
                    "accessibility": AXIsProcessTrusted(),
                    "screenRecording": CGPreflightScreenCaptureAccess(),
                    "postEvents": CGPreflightPostEventAccess(),
                ],
            ]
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
            let label = try required(p, "label")
            let a = try app(id)
            let nodes = walk(a.processIdentifier)
            let matches = nodes.filter {
                $0.role == role && $0.label.localizedCaseInsensitiveContains(label)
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
            let ns = walk(a.processIdentifier, limit: max)
            return ns.enumerated().compactMap { i, n -> Obj? in
                if !filter.isEmpty && !filter.contains(n.role) { return nil }
                return ["index": i, "role": n.role, "label": n.label, "frame": n.frame]
            }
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
        guard let (pid, original, role, label) = handles[h], pid == a.processIdentifier else {
            throw fail("Locator expired; call find again")
        }
        let n = walk(pid).first { $0.e == original && $0.role == role && $0.label == label }
        guard let e = n?.e else { throw fail("Locator expired after AX tree change; call find again") }
        if method == "readValue" { return ["value": attr(e, kAXValueAttribute) as? String ?? ""] }
        if method == "press" {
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
        guard session()["syntheticInput"] as? Bool == true, CGPreflightPostEventAccess() else {
            throw fail("Synthetic input requires unlocked console and Post Events permission")
        }
        let ev = CGEventSource(stateID: .privateState)
        let cmd = CGEventFlags.maskCommand
        func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
            let d = CGEvent(keyboardEventSource: ev, virtualKey: code, keyDown: true)
            let u = CGEvent(keyboardEventSource: ev, virtualKey: code, keyDown: false)
            d?.flags = flags
            u?.flags = flags
            d?.postToPid(pid)
            usleep(10_000)
            u?.postToPid(pid)
        }
        if method == "clearText" {
            let before = attr(e, kAXValueAttribute) as? String ?? ""
            try focusElement(e)
            key(0, cmd)
            key(51)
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
            engine.ensureDisplay()
            var nextPower = Date()
            while !stopRequested {
                if Date() >= nextPower {
                    engine.checkKill()
                    if !engine.killed {
                        engine.displayPower()
                        engine.ensureDisplay()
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
                            _ = out.withUnsafeBytes { send(client, $0.baseAddress, out.count, 0) }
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
