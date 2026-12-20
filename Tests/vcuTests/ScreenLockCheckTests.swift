import Foundation
import Synchronization
@testable import VCUCore
import XCTest

final class ScreenLockCheckTests: XCTestCase {
    private func check(_ command: [String], _ timeout: Duration = .seconds(2)) -> ScreenLockCheck.Result {
        ScreenLockCheck.run(command, timeout: timeout)
    }

    func testOnlyOneRecognizedLineIsAccepted() {
        let off = "screenLock is off"
        let log = "2026-12-20 12:34:56.123 sysadminctl[123:456] "
        XCTAssertEqual(ScreenLockCheck.parse(log + off + "\n"), .off)
        XCTAssertEqual(ScreenLockCheck.parse(log + "screenLock is on\n"), .on)
        XCTAssertEqual(ScreenLockCheck.parse("\(off)\r\n"), .off)
        for text in ["", "not\(off)", "screenLock is on \(off)", "error\n\(off)", "\(off)\n\(off)", "\(off)?"] {
            XCTAssertEqual(ScreenLockCheck.parse(text), .unrecognized)
        }
    }

    func testProbeUsesExitStatusAndCompleteOutput() {
        XCTAssertEqual(check(["/bin/echo", "sysadminctl[123:456] screenLock is off"]), .off)
        XCTAssertEqual(check(["/bin/echo", "screenLock is on"]), .on)
        XCTAssertEqual(check(["/bin/echo", "unknown"]), .unrecognized)
        XCTAssertEqual(check(["/usr/bin/false"]), .failed)
        XCTAssertEqual(check(["/missing/vcu-helper"]), .launchFailed)
        XCTAssertEqual(check([]), .launchFailed)
    }

    func testOversizedOutputCannotAuthorizeOrBlock() {
        let start = ContinuousClock.now
        let result = check(["/bin/echo", String(repeating: " ", count: 17_000) + "screenLock is off"], .milliseconds(180))
        XCTAssertTrue(result == .unreadable || result == .timedOut)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1.5))
    }

    func testTimeoutDoesNotBlockNextProbe() {
        let start = ContinuousClock.now
        XCTAssertEqual(check(["/bin/sleep", "5"], .milliseconds(100)), .timedOut)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1.5))
        XCTAssertEqual(check(["/bin/echo", "screenLock is off"]), .off)
    }
}

private final class TestProbe: Sendable {
    let instant = Mutex(ContinuousClock.now)
    let calls = Mutex(0)
    let started = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)
    let result = Mutex(ScreenLockCheck.Result.off)

    func makeCache() -> ScreenLockStatus {
        ScreenLockStatus(probe: { [self] in
            calls.withLock { $0 += 1 }
            started.signal()
            guard proceed.wait(timeout: .now() + 4) == .success else { return .timedOut }
            return result.withLock { $0 }
        }, now: { [self] in instant.withLock { $0 } })
    }
}

final class ScreenLockStatusTests: XCTestCase {
    private func eventually(_ condition: () -> Bool) -> Bool {
        let limit = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < limit {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.003)
        }
        return false
    }

    func testReadsRemainResponsiveAndOnlyOneProbeRuns() {
        let control = TestProbe()
        let cache = control.makeCache()
        defer { control.proceed.signal() }
        let start = ContinuousClock.now
        XCTAssertTrue(cache.isEnabled())
        XCTAssertEqual(control.started.wait(timeout: .now() + 1), .success)
        for _ in 0..<200 { XCTAssertTrue(cache.isEnabled()) }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1.5))
        XCTAssertEqual(control.calls.withLock { $0 }, 1)
        control.proceed.signal()
        XCTAssertTrue(eventually { !cache.isEnabled() })
        XCTAssertEqual(control.calls.withLock { $0 }, 1)
    }

    func testSlowRefreshDoesNotExtendThirtySecondLifetime() {
        let control = TestProbe()
        let cache = control.makeCache()
        defer { control.proceed.signal() }
        control.proceed.signal()
        XCTAssertTrue(cache.isEnabled())
        XCTAssertTrue(eventually { !cache.isEnabled() })
        XCTAssertEqual(control.started.wait(timeout: .now() + 1), .success)
        control.instant.withLock { $0 += .seconds(24) }
        XCTAssertFalse(cache.isEnabled())
        XCTAssertEqual(control.calls.withLock { $0 }, 1)
        control.instant.withLock { $0 += .seconds(1) }
        XCTAssertFalse(cache.isEnabled())
        XCTAssertEqual(control.started.wait(timeout: .now() + 1), .success)
        control.instant.withLock { $0 += .seconds(5) }
        XCTAssertTrue(cache.isEnabled())
        XCTAssertEqual(control.calls.withLock { $0 }, 2)
        control.proceed.signal()
        XCTAssertTrue(eventually { !cache.isEnabled() })
    }

    func testErrorImmediatelyInvalidatesPreviouslyValidOffState() {
        let control = TestProbe()
        let cache = control.makeCache()
        control.proceed.signal()
        XCTAssertTrue(cache.isEnabled())
        XCTAssertTrue(eventually { !cache.isEnabled() })
        control.result.withLock { $0 = .unrecognized }
        control.instant.withLock { $0 += .seconds(25) }
        control.proceed.signal()
        XCTAssertFalse(cache.isEnabled())
        XCTAssertTrue(eventually { cache.isEnabled() })
        XCTAssertEqual(control.calls.withLock { $0 }, 2)
    }

    func testSuspensionDoesNotResurrectAnExpiredAnswer() {
        let control = TestProbe()
        let cache = control.makeCache()
        defer { control.proceed.signal() }
        XCTAssertTrue(cache.isEnabled())
        XCTAssertEqual(control.started.wait(timeout: .now() + 1), .success)
        control.instant.withLock { $0 += .seconds(120) }
        control.proceed.signal()
        // A result captured before sleep should cause a new read, never a fresh off grant.
        XCTAssertTrue(eventually { cache.isEnabled() && control.calls.withLock { $0 } == 2 })
        XCTAssertTrue(cache.isEnabled())
    }
}
