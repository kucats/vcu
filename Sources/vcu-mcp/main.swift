import Darwin
import Foundation
import VCUCore

func line(_ o: Any) -> Data {
    ((try? JSONSerialization.data(
        withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]))
        ?? Data("{}".utf8)) + Data([10])
}
let socketPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/vcu/vcu.sock"
).path
func forward(_ method: String, _ params: Any) -> Any {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return ["error": "vcud socket unavailable"] }
    defer { close(fd) }
    guard let (addr, length) = try? makeUnixSocketAddress(socketPath) else {
        return ["error": "Invalid vcud socket path"]
    }
    let rc = withUnsafePointer(to: addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
    }
    guard rc == 0 else { return ["error": "Cannot connect to vcud"] }
    let req = line(["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
    _ = req.withUnsafeBytes { send(fd, $0.baseAddress, req.count, 0) }
    var result = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while result.count < 4_194_304 {
        let n = recv(fd, &buf, buf.count, 0)
        if n <= 0 { break }
        result.append(contentsOf: buf.prefix(n))
        if result.contains(10) { break }
    }
    guard let end = result.firstIndex(of: 10),
        let obj = try? JSONSerialization.jsonObject(with: result[..<end]) as? [String: Any]
    else { return ["error": "Invalid vcud response"] }
    if let e = obj["error"] { return ["error": e] }
    return obj["result"] ?? [:]
}
let tools: [[String: Any]] = [
    ("pressKey", "Post a named key or letter to the app's focused control",
     ["app": "string", "key": "key", "handle": "string", "modifiers": "modifiers", "repeat": "repeat"]),
    ("status", "Get daemon, permissions, display and session state", [:]),
    ("dockHome", "Return the Dock from the agent display to the main display when idle and unlocked", [:]),
    ("apps", "List allowed running apps", [:]),
    ("windows", "List windows for an allowed app", ["app": "string"]),
    (
        "find", "Find a role with optional label substring, exact identifier and DOM class token",
        ["app": "string", "role": "string", "label": "string", "identifier": "string", "domClass": "string", "nth": "integer"]
    ),
    (
        "press", "Press a located element and verify AXPress accepted",
        ["app": "string", "handle": "string", "label": "string", "ifValue": "condition"]
    ),
    ("focus", "Focus a located element", ["app": "string", "handle": "string", "label": "string"]),
    (
        "setValue", "Set a value and read it back",
        ["app": "string", "handle": "string", "label": "string", "text": "string"]
    ),
    (
        "typeText", "Focus then type paced text and wait for stable read-back",
        ["app": "string", "handle": "string", "label": "string", "text": "string"]
    ),
    (
        "clearText", "Select all with Cmd+A then Delete; return read-back",
        ["app": "string", "handle": "string", "label": "string"]
    ),
    (
        "readValue", "Read the current AXValue",
        ["app": "string", "handle": "string", "label": "string"]
    ),
    (
        "snapshot", "Return a compact role/label/frame snapshot",
        ["app": "string", "maxNodes": "integer", "roles": "array", "under": "string", "maxDepth": "integer"]
    ),
    (
        "moveToAgentDisplay", "Move a named app window to the agent display",
        ["app": "string", "windowTitle": "string"]
    ),
    ("moveBack", "Move a named app window to origin", ["app": "string", "windowTitle": "string"]),
    ("captureWindow", "Capture app window to PNG", ["app": "string", "windowTitle": "string"]),
    ("captureAgentDisplay", "Capture the agent display to PNG", [:]),
    (
        "saveDialog",
        "Answer the app's open Save panel (e.g. a Chrome download): go to an absolute directory, set the file name, press Save. extension keep|native answers the 'You have used the extension' sheet (keep = the typed name, default). convert (e.g. png) rewrites the saved bytes into that format when they do not match the name (needs waitForFile). The result reports the final path, the on-disk format and any name/format mismatch. Any failure cancels the panel. app may also be panel:<bundle id> in other tools to reach the panel service.",
        ["app": "string", "directory": "string", "filename": "string", "overwrite": "boolean",
         "createDirectory": "boolean", "waitForFile": "integer", "extension": "extension", "convert": "string"]
    ),
    (
        "wakeForAction", "Temporarily wake display when asleep; refuses password lock",
        ["seconds": "integer"]
    ), ("kill", "Stop actions and release power/display resources", [:]),
].map { name, description, props in
    let properties = props.mapValues { t -> [String: Any] in
        switch t {
        case "array": return ["type": "array", "items": ["type": "string"]]
        case "key": return ["type": "string", "enum": KeyName.names]
        case "modifiers":
            return ["type": "array", "items": ["type": "string", "enum": ["cmd", "shift", "option", "control"]]]
        case "repeat": return ["type": "integer", "minimum": 1, "maximum": 20]
        case "extension": return ["type": "string", "enum": ExtensionAlert.Policy.allCases.map(\.rawValue)]
        case "condition":
            return ["type": "object", "required": ["handle", "equals"],
                    "properties": ["handle": ["type": "string"], "equals": ["type": "string"]]]
        default: return ["type": t]
        }
    }
    var optional: Set<String> = ["nth", "maxNodes", "roles", "label", "identifier", "domClass",
                                 "maxDepth", "under", "modifiers", "repeat", "ifValue",
                                 "overwrite", "createDirectory", "waitForFile", "extension", "convert"]
    if name == "pressKey" { optional.insert("handle") }
    return [
        "name": name, "description": description,
        "inputSchema": [
            "type": "object", "properties": properties,
            "required": properties.keys.filter { !optional.contains($0) }.sorted(),
            "additionalProperties": false,
        ],
    ]
}
while let s = readLine() {
    guard let req = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
        let method = req["method"] as? String
    else { continue }
    let id = req["id"] ?? NSNull()
    var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
    switch method {
    case "initialize":
        response["result"] = [
            "protocolVersion": req["params"].flatMap { ($0 as? [String: Any])?["protocolVersion"] }
                ?? "2024-11-05", "capabilities": ["tools": [:]],
            "serverInfo": ["name": "vcu-mcp", "version": "1.0.0"],
        ]
    case "notifications/initialized": continue
    case "ping": response["result"] = [:]
    case "tools/list": response["result"] = ["tools": tools]
    case "tools/call":
        let p = req["params"] as? [String: Any] ?? [:]
        let name = p["name"] as? String ?? ""
        let args = p["arguments"] as? [String: Any] ?? [:]
        let found = tools.contains { ($0["name"] as? String) == name }
        if !found {
            response["error"] = ["code": -32602, "message": "Unknown tool"]
        } else {
            let result = forward(name, args)
            response["result"] = [
                "content": [
                    ["type": "text", "text": String(data: line(result).dropLast(), encoding: .utf8) ?? "{}"]
                ], "isError": (result as? [String: Any])?["error"] != nil,
            ]
        }
    default: response["error"] = ["code": -32601, "message": "Method not found"]
    }
    if req["id"] != nil { FileHandle.standardOutput.write(line(response)) }
}
