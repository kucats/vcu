import AppKit
import ApplicationServices

let usage = """
apps | windows <app> | capture <windowID> <out.png> | ax <pid> [maxDepth]
press <pid> <index> | focus <pid> <index> | setvalue <pid> <index> <text>
key <pid> <keyname> [--tap] | type <pid> <text> [--tap] | click <pid> <globalX> <globalY> [--tap]
lockstate | matrix <app>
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
            try inputAllowed(p)
            let dump = try tree(p, depth: 64, stopAt: i)
            guard i < dump.elements.count else { throw Failure("Index absent from fresh tree") }
            let el = dump.elements[i]
            try inputAllowed(p)
            switch cmd {
            case "press": try checked(AXUIElementPerformAction(el, kAXPressAction as CFString), "AXPress")
            case "focus": try checked(AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue), "AXFocused")
            default: try checked(AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, args[2] as CFString), "AXValue")
            }
            return ["status": "ok", "index": i]
        case "key", "type", "click":
            let n = cmd == "click" ? 3 : 2
            try count(n...(n+1))
            let tap = args.count == n + 1
            guard !tap || args.last == "--tap" else { throw Failure(usage) }
            return try send(cmd, pid: pid(), args: Array(args[1..<n]), tap: tap)
        case "matrix":
            try count(1...1)
            return await matrix(args[0])
        default: throw Failure(usage)
        }
    }
    @MainActor static func main() async {
        let start = now()
        let args = Array(CommandLine.arguments.dropFirst())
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
