import ApplicationServices
import Foundation
import notify

public func geminiTrusted() -> Bool {
    if #available(macOS 27.3, *),
       let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kAXTrustedCheckOptionTargetBundleIdentifier"),
       let key = symbol.load(as: Unmanaged<CFString>?.self)?.takeUnretainedValue() {
        return AXIsProcessTrustedWithOptions([key as String: "com.google.GeminiMacOS"] as CFDictionary)
    }
    return AXIsProcessTrusted()
}

private func lookup<T>(_ framework: String, _ name: String, as: T.Type) -> T? {
    let path = "/System/Library/PrivateFrameworks/\(framework).framework/\(framework)"
    guard let handle = dlopen(path, RTLD_LAZY), let symbol = dlsym(handle, name) else { return nil }
    return unsafeBitCast(symbol, to: T.self)
}

enum SystemProbe {
    static let keybag = lookup("MobileKeyBag", "MKBGetDeviceLockState",
                               as: (@convention(c) @Sendable (CFDictionary?) -> Int32).self)
    static let saver = lookup("login", "SACScreenSaverIsRunning", as: (@convention(c) @Sendable () -> Int32).self)
    static let stop = lookup("login", "SACScreenSaverStopNow", as: (@convention(c) @Sendable () -> Void).self)

    static func lockUI() -> Bool? {
        var token: Int32 = 0
        guard notify_register_check("com.apple.sessionagent.screenLockUIIsShowing", &token) == 0 else { return nil }
        defer { notify_cancel(token) }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == 0 else { return nil }
        return state != 0
    }
}

extension ScreenLockSleepSnapshot {
    public static func current() -> Self {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = session.map { $0["CGSSessionScreenIsLocked"] as? Bool ?? false }
        let deadline = session?["CGSSessionScreenLockedTime"] as? Double
        return Self(screenLocked: locked, displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                    lockUI: SystemProbe.lockUI(), keybag: SystemProbe.keybag?(nil),
                    saver: (SystemProbe.saver?() ?? 0) != 0,
                    remaining: locked == true ? deadline.map { $0 - Date().timeIntervalSince1970 } : nil)
    }
}

extension ScreenLockSleepSnapshot {
    static func checkBeforeAction() throws {
        try Task.checkCancellation()
        let snapshot = current()
        if snapshot.isPasswordRequired() { throw snapshot }
    }

    // Notifications only wake the waiter. Re-read authoritative signals even if the
    // unlock arrived before registration or the notification was spurious.
    public static func waitForUnlock(until deadline: ContinuousClock.Instant,
                                     read: @Sendable () -> Self) async throws {
        let (events, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var token: Int32 = 0
        let registered = notify_register_dispatch("com.apple.sessionagent.screenLockUIIsShowing",
                                                  &token, .global()) { _ in sink.yield(()) } == 0
        let timer = Task {
            // Bound recovery if a notification is lost or precedes keybag unlock.
            while !Task.isCancelled {
                try await Task.sleep(until: min(deadline, .now + .seconds(3)), clock: .continuous)
                sink.yield(())
                if ContinuousClock.now >= deadline { break }
            }
        }
        defer {
            if registered { notify_cancel(token) }
            timer.cancel()
            sink.finish()
        }
        sink.yield(())
        for await _ in events {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            let snapshot = read()
            if snapshot.screenLocked == false && !snapshot.isPasswordRequired() && !snapshot.saver { return }
        }
        throw CancellationError()
    }
}
