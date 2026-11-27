// vcu-dark: keep the GUI available for agents without lighting the screen while the user is away.
// Holds a PreventUserIdleDisplaySleep assertion (so loginwindow never puts the session behind the lock screen and AX
// keeps the windows), turns the built-in panel to brightness 0 after <darkAfter> seconds without HID input, and
// restores the user's brightness on the first input. Refuses to run while screen lock (password after sleep) is on:
// then keeping the display awake would bypass the user's lock. Always restores brightness on exit.
//   vcu-dark [darkAfterSeconds=120] [runSeconds=0 (forever)]
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias SetB = @convention(c) (CGDirectDisplayID, Float) -> Int32
let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
guard let ds, let g = dlsym(ds, "DisplayServicesGetBrightness"), let s = dlsym(ds, "DisplayServicesSetBrightness") else {
    print("{\"error\":\"DisplayServices brightness symbols not found\"}"); exit(2)
}
let getB = unsafeBitCast(g, to: GetB.self), setB = unsafeBitCast(s, to: SetB.self)

func log(_ d: [String: Any]) {
    var x = d; x["time"] = ISO8601DateFormatter().string(from: Date())
    if let j = try? JSONSerialization.data(withJSONObject: x, options: [.sortedKeys]) { print(String(data: j, encoding: .utf8)!); fflush(stdout) }
}
func hidIdle() -> Double {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    defer { IOObjectRelease(svc) }
    guard let v = IORegistryEntryCreateCFProperty(svc, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
    else { return 0 }
    return v.doubleValue / 1e9
}
func screenLockOn() -> Bool {   // sysadminctl -screenLock status prints "screenLock is off" or "... delay is N seconds"
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysadminctl"); p.arguments = ["-screenLock", "status"]
    let pipe = Pipe(); p.standardError = pipe; p.standardOutput = pipe
    try? p.run(); p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return !out.contains("screenLock is off")
}
func builtin() -> CGDirectDisplayID {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16); var n: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? CGMainDisplayID()
}

let args = CommandLine.arguments
let darkAfter = args.count > 1 ? Double(args[1]) ?? 120 : 120
let runFor = args.count > 2 ? Double(args[2]) ?? 0 : 0
if screenLockOn() { log(["event": "refused", "why": "screen lock is on: keeping the display awake would bypass it"]); exit(3) }

let display = builtin()
var assertion: IOPMAssertionID = 0
let ok = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                     "vcu-dark: agents keep the GUI; panel dark while the user is away" as CFString, &assertion)
var saved: Float = 0.5
var dark = false
@MainActor func restore(_ why: String) {
    if dark { _ = setB(display, saved); dark = false; log(["event": "restored", "brightness": saved, "why": why]) }
}
for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig) { _ in
    // async-signal context: do the minimum and exit; brightness is restored by the main loop's flag check is not
    // possible here, so restore directly (DisplayServices call is a Mach message; acceptable for this experiment)
    exitRequested = true
} }
nonisolated(unsafe) var exitRequested = false
log(["event": "start", "assertion": ok == kIOReturnSuccess, "display": display, "darkAfter": darkAfter, "runFor": runFor])
let t0 = Date()
while !exitRequested && (runFor <= 0 || Date().timeIntervalSince(t0) < runFor) {
    let idle = hidIdle()
    if !dark && idle >= darkAfter {
        var b: Float = 0; _ = getB(display, &b)
        if b > 0.01 { saved = b }
        if screenLockOn() { log(["event": "stop", "why": "screen lock was turned on"]); break }
        _ = setB(display, 0); dark = true
        log(["event": "dark", "idle": idle, "saved": saved])
    } else if dark && idle < 1.5 {
        restore("user input")
    }
    Thread.sleep(forTimeInterval: dark ? 0.25 : 1.0)
}
restore(exitRequested ? "signal" : "end")
IOPMAssertionRelease(assertion)
log(["event": "exit"])
