import AppKit
import ApplicationServices
import IOKit

typealias JSON = [String: Any]
struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func elapsed(_ start: UInt64) -> Double { Double(now() - start) / 1_000_000 }
func nullable<T>(_ x: T?) -> Any { x.map { $0 as Any } ?? NSNull() }
func permissions() -> JSON {
    ["accessibility": AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": false] as CFDictionary),
     "screenRecording": CGPreflightScreenCaptureAccess(), "postEvents": CGPreflightPostEventAccess()]
}
func session() -> JSON {
    let info = CGSessionCopyCurrentDictionary() as? JSON
    let flag = info?["CGSSessionScreenIsLocked"] as? Bool
    let console = info?[kCGSessionOnConsoleKey as String] as? Bool
    // The observed lock key is commonly absent when the session is unlocked.
    return ["dictionaryAvailable": info != nil, "onConsole": nullable(console),
            "locked": nullable(flag ?? (console == true ? false : nil)),
            "lockKeyPresent": flag != nil]
}
func lockState() -> JSON {
    var result = session()
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"))
    var state: Int?
    if service != 0 {
        defer { IOObjectRelease(service) }
        let power = IORegistryEntryCreateCFProperty(service, "IOPowerManagement" as CFString,
                                                     kCFAllocatorDefault, 0)?.takeRetainedValue() as? JSON
        state = power?["CurrentPowerState"] as? Int
    }
    result["ioDisplayWranglerPowerState"] = nullable(state)
    result["displayAsleepIOKit"] = nullable(state.map { $0 < 4 })
    let display = CGMainDisplayID()
    result["mainDisplayAsleepCG"] = nullable(display == 0 ? nil : CGDisplayIsAsleep(display) != 0)
    return result
}
@MainActor func running() -> [NSRunningApplication] { NSWorkspace.shared.runningApplications }
@MainActor func resolve(_ query: String) throws -> NSRunningApplication {
    let matches = running().filter { app in
        if query.hasPrefix("/") {
            return app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path ==
                URL(fileURLWithPath: query).resolvingSymlinksInPath().standardizedFileURL.path
        }
        return [app.bundleIdentifier, app.localizedName, app.bundleURL?.lastPathComponent]
            .compactMap { $0 }.contains { $0.caseInsensitiveCompare(query) == .orderedSame }
    }
    guard matches.count == 1 else {
        throw Failure(matches.isEmpty ? "No matching running application" : "Ambiguous running application")
    }
    return matches[0]
}
struct Window {
    let id: CGWindowID, pid: pid_t, title: String?, bounds: CGRect, onScreen: Bool, layer: Int
    var json: JSON {
        ["id": id, "pid": pid, "title": nullable(title), "onScreen": onScreen, "layer": layer,
         "bounds": ["x": bounds.minX, "y": bounds.minY, "width": bounds.width, "height": bounds.height]]
    }
}
func windows() throws -> [Window] {
    guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [JSON] else {
        throw Failure("CGWindowListCopyWindowInfo returned nil")
    }
    return list.compactMap { row in
        guard let id = row[kCGWindowNumber as String] as? UInt32,
              let pid = row[kCGWindowOwnerPID as String] as? Int32,
              let frame = row[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: frame) else { return nil }
        return Window(id: id, pid: pid, title: row[kCGWindowName as String] as? String,
                      bounds: bounds, onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
                      layer: row[kCGWindowLayer as String] as? Int ?? 0)
    }
}
