import CoreGraphics
import Foundation

public enum DockLocation: Equatable {
    case visible(CGDirectDisplayID)
    case autohide
    case unknown

    /// AX already identifies the bar. Only its visible intersection with a display matters.
    public static func location(of frame: CGRect, on displays: [CGDirectDisplayID: CGRect]) -> DockLocation {
        guard !frame.isEmpty else { return .autohide }
        guard !frame.isInfinite else { return .unknown }
        var display: CGDirectDisplayID?
        for (id, bounds) in displays where !bounds.intersection(frame).isEmpty {
            guard display == nil else { return .unknown }
            display = id
        }
        return display.map { .visible($0) } ?? .autohide
    }

    /// Windows have already been filtered to on-screen Dock-owned windows at the Dock level.
    public static func display(for windows: [CGRect], on displays: [CGDirectDisplayID: CGRect])
        -> CGDirectDisplayID?
    {
        var matches = Set<CGDirectDisplayID>()
        for window in windows where !window.isEmpty && !window.isInfinite {
            // A Dock backstop can cover a whole screen or even span multiple screens.
            guard !displays.values.contains(where: { window.contains($0) }) else { continue }
            for (id, screen) in displays {
                let bar = screen.intersection(window)
                guard !bar.isEmpty, screen.contains(CGPoint(x: window.midX, y: window.midY)) else { continue }
                // Allow for the inset and shadow around the visible bar.
                let margin: CGFloat = 16
                let bottom = bar.width > bar.height && bar.height < screen.height / 2
                    && screen.maxY - bar.maxY <= margin
                let side = bar.height > bar.width && bar.width < screen.width / 2
                    && min(bar.minX - screen.minX, screen.maxX - bar.maxX) <= margin
                if bottom || side { matches.insert(id) }
            }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

public enum DockHomePolicy {
    public static let idleThreshold: TimeInterval = 120
    public static let retryInterval: TimeInterval = 300

    public static func permitsInput(idle: TimeInterval, unlockedConsole: Bool) -> Bool {
        unlockedConsole && idle >= idleThreshold
    }

    public static func canAttempt(now: TimeInterval, lastAttempt: TimeInterval?) -> Bool {
        guard let lastAttempt else { return true }
        return now - lastAttempt >= retryInterval
    }
}
