import Darwin
import Foundation

/// Errors raised while preparing a local Unix-domain socket address.
public enum UnixSocketAddressError: Error {
    /// The path does not fit in `sockaddr_un.sun_path`.
    case pathTooLong
}

/// Builds a Unix socket address without overlapping access to `sun_path`.
public func makeUnixSocketAddress(_ path: String) throws -> (sockaddr_un, socklen_t) {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    var pathBuffer = [CChar](repeating: 0, count: capacity)
    let copied = path.withCString { source in
        strlcpy(&pathBuffer, source, capacity)
    }
    guard copied < capacity else {
        throw UnixSocketAddressError.pathTooLong
    }
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
        _ = destination.copyBytes(from: pathBuffer.map { UInt8(bitPattern: $0) })
    }
    // Darwin's sockaddr_un starts with sun_len and sun_family (one byte each): the path begins at that offset.
    // Counting only sa_family_t cut the last character off the bound path ("vcu.sock" became "vcu.soc").
    let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 2
    let length = socklen_t(pathOffset + copied + 1)
    address.sun_len = UInt8(truncatingIfNeeded: Int(length))
    return (address, length)
}

public enum RPCFramingError: Error { case tooLarge }
public struct JSONLineFramer {
    public private(set) var buffer = Data()
    public let maximum: Int
    public init(maximum: Int = 4_194_304) { self.maximum = maximum }
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        guard buffer.count <= maximum else { throw RPCFramingError.tooLarge }
        var out = [Data]()
        while let i = buffer.firstIndex(of: 10) {
            out.append(buffer[..<i])
            buffer.removeSubrange(...i)
        }
        return out
    }
}
public struct AllowList {
    public var bundleIDs: Set<String>
    public init(_ bundleIDs: Set<String>) { self.bundleIDs = bundleIDs }
    public func permits(_ bundleID: String) -> Bool { bundleIDs.contains(bundleID) }
}
public enum AuditRedaction {
    public static func fields(
        client: String, method: String, params: [String: Any], result: String, timingMs: Double
    ) -> [String: Any] {
        var row: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: Date()), "client": client, "method": method,
            "result": result, "timingMs": timingMs,
        ]
        for key in ["app", "windowTitle", "role", "label", "handle"] {
            if let x = params[key] {
                row[key == "app" ? "targetApp" : (key == "handle" ? "elementLocator" : key)] = x
            }
        }
        if let s = params["text"] as? String { row["textLength"] = s.count }
        if let s = params["value"] as? String { row["valueLength"] = s.count }
        return row
    }
}
public struct LocatorCandidate {
    public let role: String, label: String
    public init(role: String, label: String) {
        self.role = role
        self.label = label
    }
}
public protocol AXTreeProtocol { var candidates: [LocatorCandidate] { get } }
public enum LocatorMatching {
    public static func indices(_ nodes: [LocatorCandidate], role: String, label: String) -> [Int] {
        nodes.indices.filter {
            nodes[$0].role == role && nodes[$0].label.localizedCaseInsensitiveContains(label)
        }
    }
    public static func indices(in tree: AXTreeProtocol, role: String, label: String) -> [Int] {
        indices(tree.candidates, role: role, label: label)
    }
}
