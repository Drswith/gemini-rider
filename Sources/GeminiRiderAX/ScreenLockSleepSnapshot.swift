import Foundation
import IOKit.pwr_mgt

public struct ScreenLockSleepSnapshot: Error, Sendable {
    let screenLocked: Bool?
    let displayAsleep: Bool
    let lockUI: Bool?
    let keybag: Int32?
    let saver: Bool
    let remaining: Double?

    // A missing signal can settle during wake. A positive lock signal always wins.
    var password: Bool? {
        if lockUI == true || keybag.map({ ![0, 2, 3].contains($0) }) == true { return true }
        guard let screenLocked else { return nil }
        if screenLocked {
            guard let remaining, remaining.isFinite else { return nil }
            if remaining <= 5 { return true }
        }
        if screenLocked || displayAsleep || saver {
            guard keybag != nil, lockUI != nil else { return nil }
        }
        return false
    }

    public var confirmedPasswordLock: Bool { password == true }

    public func isPasswordRequired() -> Bool { password != false }

    public var diagnostic: [String: Any] {
        var info: [String: Any] = [
            "screen_locked": screenLocked as Any? ?? NSNull(),
            "display_asleep": displayAsleep,
            "password_required": isPasswordRequired(),
            "keybag_lock_state": keybag as Any? ?? NSNull(),
            "lock_ui": lockUI as Any? ?? NSNull(),
            "screen_saver": saver,
            "grace_remaining_sec": NSNull(),
        ]
        if let remaining, remaining.isFinite { info["grace_remaining_sec"] = max(0, floor(remaining)) }
        return info
    }

    static func prepare(read: () -> Self, wake: () throws -> Void, stop: () throws -> Void,
                        timeout: Duration = .milliseconds(1200)) async throws {
        let deadline = ContinuousClock.now + timeout
        var woke = false
        var stopped = false
        while true {
            try Task.checkCancellation()
            let snapshot = read()
            if snapshot.password == true { throw snapshot }
            if snapshot.password == false {
                if !snapshot.displayAsleep && !snapshot.saver && snapshot.screenLocked == false { return }
                guard ContinuousClock.now < deadline else { throw snapshot }
                if snapshot.displayAsleep && !woke {
                    try wake()
                    woke = true
                } else if !snapshot.displayAsleep && !stopped {
                    try stop()
                    stopped = true
                }
            }
            guard ContinuousClock.now < deadline else { throw snapshot }
            try await Task.sleep(until: min(deadline, .now + .milliseconds(50)), clock: .continuous)
        }
    }

    public static func withAwakeDisplay<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        let reason = "GeminiRider UI dispatch" as CFString
        var activity: IOPMAssertionID = 0
        defer { if activity != 0 { IOPMAssertionRelease(activity) } }
        try await prepare(read: current, wake: {
            guard IOPMAssertionDeclareUserActivity(reason, kIOPMUserActiveLocal, &activity) == kIOReturnSuccess
            else { throw POSIXError(.EIO) }
        }, stop: {
            guard let stop = SystemProbe.stop else { throw POSIXError(.ENOTSUP) }
            stop()
        })
        var assertion: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                          UInt32(kIOPMAssertionLevelOn), reason, &assertion) == kIOReturnSuccess
        else { throw POSIXError(.EIO) }
        defer { IOPMAssertionRelease(assertion) }
        try Task.checkCancellation()
        return try await operation()
    }
}
