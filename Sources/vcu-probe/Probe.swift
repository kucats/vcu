import AppKit
import ApplicationServices

let usage = """
apps | windows <app> | capture <windowID> <out.png> | ax <pid> [maxDepth]
press <pid> <index> | focus <pid> <index> | setvalue <pid> <index> <text>\npressby|focusby <pid> <role|*> <label> | setvalueby <pid> <role|*> <label> <text>
find2 <pid> <role|*> <label> [--predicate] | textmatrix <pid> <role|*> <label> <text>
key <pid> <keyname> [--tap] | type <pid> <text> [--tap] | click <pid> <globalX> <globalY> [--tap]
lockstate | matrix <app> | lockprobe <pid> | hold <pid> <seconds> [--accessory]
movewin <pid> <title substring> <displayID> | capture-display <displayID> <out.png>
"""
@MainActor func matrix(_ app: String) async -> JSON {
    var rows = [JSON]()
    let before = lockState()
    let start = now()
    do {
        let target = try resolve(app)
        let pid = target.processIdentifier
        var selected: Window?
        var basis = "frontmost on-screen layer-zero window, then first off-screen layer-zero window"
        do {
            let candidates = try windows().filter { $0.pid == pid }
            let normal = candidates.filter { $0.layer == 0 }
            if AXIsProcessTrusted(),
               let main = readAX(AXUIElementCreateApplication(pid), kAXMainWindowAttribute).1,
               CFGetTypeID(main) == AXUIElementGetTypeID(),
               let title = readAX(main as! AXUIElement, kAXTitleAttribute).1 as? String, !title.isEmpty {
                let matches = normal.filter { $0.title == title }
                if matches.count == 1 { selected = matches[0]; basis = "unique AXMainWindow title match" }
            }
            selected = selected ?? normal.first(where: { $0.onScreen }) ?? normal.first
            rows.append(["probe": "windows", "status": "ok", "count": candidates.count, "ms": elapsed(start)])
        } catch { rows.append(["probe": "windows", "status": "error", "error": error.localizedDescription, "ms": elapsed(start)]) }
        if let selected {
            var row = await capture(selected.id, output: nil)
            row["probe"] = "capture"
            row["selection"] = basis
            rows.append(row)
        } else {
            rows.append(["probe": "capture", "status": "skipped", "reason": "No candidate window", "ms": 0])
        }
        let axStart = now()
        do {
            let dump = try tree(pid, depth: 6)
            rows.append(["probe": "ax", "status": dump.truncated || !dump.readErrors.isEmpty ? "partial" : "ok",
                         "nodes": dump.elements.count, "childReadErrors": dump.readErrors, "truncated": dump.truncated,
                         "ms": elapsed(axStart)])
        } catch { rows.append(["probe": "ax", "status": "error", "error": error.localizedDescription, "ms": elapsed(axStart)]) }
    } catch {
        rows.append(["probe": "resolve", "status": "error", "error": error.localizedDescription, "ms": elapsed(start)])
        for name in ["windows", "capture", "ax"] {
            rows.append(["probe": name, "status": "skipped", "reason": "No resolved PID", "ms": 0])
        }
    }
    return ["sessionBefore": before, "sessionAfter": lockState(), "capabilities": rows]
}
@main struct Probe {
    @MainActor static func run(_ cmd: String, _ args: [String]) async throws -> JSON {
        func count(_ range: ClosedRange<Int>) throws {
            guard range.contains(args.count) else { throw Failure(usage) }
        }
        func pid() throws -> pid_t {
            guard let p = pid_t(args[0]), p > 0 else { throw Failure("Expected positive PID") }
            return p
        }
        switch cmd {
        case "lockstate":
            try count(0...0)
            return lockState()
        case "apps":
            try count(0...0)
            return ["apps": running().map { ["name": nullable($0.localizedName), "pid": $0.processIdentifier,
                "bundle": nullable($0.bundleIdentifier), "path": nullable($0.bundleURL?.path)] as JSON }]
        case "windows":
            try count(1...1)
            let p = try resolve(args[0]).processIdentifier
            return ["pid": p, "windows": try windows().filter { $0.pid == p }.map(\.json)]
        case "capture":
            try count(2...2)
            guard let id = CGWindowID(args[0]), id > 0 else { throw Failure("Expected positive window ID") }
            return await capture(id, output: URL(fileURLWithPath: args[1]))
        case "capture-display":
            try count(2...2)
            guard let id = CGDirectDisplayID(args[0]), id > 0 else { throw Failure("Expected positive display ID") }
            return await captureDisplay(id, output: URL(fileURLWithPath: args[1]))
        case "movewin":
            try count(3...3)
            guard let displayID = CGDirectDisplayID(args[2]), displayID > 0,
                  CGDisplayIsOnline(displayID) != 0 else { throw Failure("Expected online display ID") }
            let p = try pid()
            guard AXIsProcessTrusted() else { throw Failure("Accessibility preflight denied") }
            let candidates = try windows().filter { $0.pid == p && ($0.title ?? "").localizedCaseInsensitiveContains(args[1]) && $0.layer == 0 }
            guard candidates.count == 1, let win = candidates.first else { throw Failure("Expected exactly one matching layer-zero window; found \(candidates.count)") }
            guard let match = try findElement(p, role: "AXWindow", text: args[1]) else { throw Failure("No matching AX window") }
            let element = match.0
            let frame = CGDisplayBounds(displayID)
            let target = CGPoint(x: frame.minX + 40, y: frame.minY + 40)
            var requested = target
            guard let position = AXValueCreate(.cgPoint, &requested) else { throw Failure("Could not create AXPosition value") }
            try checked(AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position), "AXPosition")
            guard let raw = readAX(element, kAXPositionAttribute).1 else { throw Failure("Could not read back AXPosition") }
            var actual = CGPoint.zero
            guard AXValueGetValue(raw as! AXValue, .cgPoint, &actual) else { throw Failure("Could not decode read-back AXPosition") }
            let after = try windows().first { $0.id == win.id }
            return ["status": "ok", "pid": p, "windowID": win.id, "title": nullable(win.title), "displayID": displayID,
                    "requestedAXPosition": ["x": target.x, "y": target.y], "AXPosition": ["x": actual.x, "y": actual.y],
                    "CGWindowBounds": after?.json["bounds"] ?? NSNull()]
        case "ax":
            try count(1...2)
            guard let depth = Int(args.count == 2 ? args[1] : "6"), (0...64).contains(depth)
            else { throw Failure("Depth must be 0...64") }
            let dump = try tree(pid(), depth: depth)
            return ["tree": dump.lines.joined(separator: "\n"), "nodes": dump.elements.count,
                    "truncated": dump.truncated, "childReadErrors": dump.readErrors]
        case "press", "focus", "setvalue":
            let n = cmd == "setvalue" ? 3 : 2
            try count(n...n)
            guard let i = Int(args[1]), (0..<4096).contains(i) else { throw Failure("Invalid index") }
            let p = try pid()
            try inputAllowed(p, semantic: true)
            let dump = try tree(p, depth: 64, stopAt: i)
            guard i < dump.elements.count else { throw Failure("Index absent from fresh tree") }
            let el = dump.elements[i]
            try inputAllowed(p, semantic: true)
            switch cmd {
            case "press": try checked(AXUIElementPerformAction(el, kAXPressAction as CFString), "AXPress")
            case "focus": try checked(AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue), "AXFocused")
            default: try checked(AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, args[2] as CFString), "AXValue")
            }
            return ["status": "ok", "index": i]
        case "pressby", "focusby", "setvalueby":
            // <pid> <AXRole|*> <label substring> [value]: find and act in one walk (indices are not stable across walks)
            let n = cmd == "setvalueby" ? 4 : 3
            try count(n...n)
            let p = try pid()
            try inputAllowed(p, semantic: true)
            let t0 = now()
            guard let (el, role, visited) = try findElement(p, role: args[1], text: args[2]) else { throw Failure("No \(args[1]) labelled '\(args[2])'") }
            let found = elapsed(t0)
            try inputAllowed(p, semantic: true)
            switch cmd {
            case "pressby": try checked(AXUIElementPerformAction(el, kAXPressAction as CFString), "AXPress")
            case "focusby": try checked(AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue), "AXFocused")
            default: try checked(AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, args[3] as CFString), "AXValue")
            }
            return ["status": "ok", "role": role, "visited": visited, "findMs": found]
        case "find2":
            try count(3...4)
            guard args.count == 3 || args[3] == "--predicate" else { throw Failure(usage) }
            return try find2(try pid(), role: args[1], label: args[2], predicate: args.count == 4)
        case "textmatrix":
            try count(4...4)
            return try textMatrix(try pid(), role: args[1], label: args[2], text: args[3])
        case "key", "type", "click":
            let n = cmd == "click" ? 3 : 2
            try count(n...(n+1))
            let tap = args.count == n + 1
            guard !tap || args.last == "--tap" else { throw Failure(usage) }
            return try send(cmd, pid: pid(), args: Array(args[1..<n]), tap: tap)
        case "rootprobe":
            // <pid> <x> <y>: which routes to an app's windows answer (locked-screen research)
            try count(3...3)
            let p = try pid()
            let app = AXUIElementCreateApplication(p)
            AXUIElementSetMessagingTimeout(app, 2)
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            var out = JSON()
            for name in ["AXChildren", "AXWindows", "AXMainWindow", "AXFocusedWindow", "AXChildrenInNavigationOrder", "AXFocusedUIElement", "AXExtrasMenuBar"] {
                let (code, raw) = readAX(app, name)
                let n = (raw as? [AXUIElement])?.count ?? (raw == nil ? 0 : 1)
                out[name] = ["code": Int(code.rawValue), "count": n]
            }
            var hit: AXUIElement?
            let sys = AXUIElementCreateSystemWide()
            let code = AXUIElementCopyElementAtPosition(sys, Float(args[1]) ?? 0, Float(args[2]) ?? 0, &hit)
            var chain = [String]()
            var cur = hit
            while let e = cur, chain.count < 40 {
                let role = readAX(e, kAXRoleAttribute).1 as? String ?? "?"
                let label = (readAX(e, kAXDescriptionAttribute).1 as? String) ?? (readAX(e, kAXTitleAttribute).1 as? String) ?? ""
                var epid: pid_t = 0; AXUIElementGetPid(e, &epid)
                chain.append("\(role) pid=\(epid) \(label.prefix(40))")
                cur = readAX(e, kAXParentAttribute).1.map { $0 as! AXUIElement }
            }
            out["hitTest"] = ["code": Int(code.rawValue), "chain": chain]
            return out
        case "matrix":
            try count(1...1)
            return await matrix(args[0])
        case "lockprobe":
            try count(1...1)
            return try lockProbe(pid())
        case "hold":
            try count(2...2)
            guard let seconds = Int(args[1]), (1...3600).contains(seconds) else { throw Failure("Seconds must be 1...3600") }
            return try hold(pid(), seconds: seconds)
        default: throw Failure(usage)
        }
    }
    @MainActor static func main() async {
        let start = now()
        var args = Array(CommandLine.arguments.dropFirst())
        if let option = args.firstIndex(of: "--accessory") {
            args.remove(at: option)
            let app = NSApplication.shared
            _ = app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
        let cmd = args.first ?? ""
        var json: JSON = ["command": cmd, "permissions": permissions()]
        var failed = false
        do {
            let result = try await run(cmd, Array(args.dropFirst()))
            json["result"] = result
            failed = result["status"] as? String == "error"
        } catch {
            json["error"] = error.localizedDescription
            failed = true
        }
        json["elapsedMs"] = elapsed(start)
        do {
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            FileHandle.standardOutput.write(data + Data([10]))
        } catch { exit(2) }
        if failed { exit(1) }
    }
}
