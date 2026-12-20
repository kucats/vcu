import Foundation
import Synchronization

/// A single background reader serves both the power loop and the request loop.
/// No password policy is ever changed. Unknown or expired answers count as locked.
public final class ScreenLockStatus: Sendable {
    private struct State: Sendable {
        var reading: (at: ContinuousClock.Instant, value: ScreenLockCheck.Result)?
        var probing = false
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "vcu.screen-lock", qos: .utility)
    private let probe: @Sendable () -> ScreenLockCheck.Result
    private let now: @Sendable () -> ContinuousClock.Instant

    public convenience init() {
        self.init(probe: { ScreenLockCheck.query() }, now: { .now })
    }

    init(probe: @escaping @Sendable () -> ScreenLockCheck.Result,
         now: @escaping @Sendable () -> ContinuousClock.Instant)
    {
        self.probe = probe
        self.now = now
    }

    public func isEnabled() -> Bool {
        let t = now()
        let (refresh, enabled) = state.withLock { state -> (Bool, Bool) in
            let age = state.reading?.at.duration(to: t) ?? .seconds(30)
            let refresh = !state.probing && age >= .seconds(25)
            if refresh { state.probing = true }
            let enabled = age < .zero || age >= .seconds(30) || state.reading?.value != .off
            return (refresh, enabled)
        }
        if refresh {
            queue.async { [self] in
                // Start the TTL before the probe. Waiting or sleeping cannot extend it.
                let result = probe()
                let previous = state.withLock { state in
                    let old = state.reading?.value
                    state.reading = (t, result)
                    state.probing = false
                    return old
                }
                if result != previous, result != .on, result != .off {
                    let message = "vcud screen lock query \(result.rawValue), assuming enabled\n"
                    try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
                }
            }
        }
        return enabled
    }
}
