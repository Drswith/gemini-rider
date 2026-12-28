import GeminiRiderAX
import Foundation
import GeminiRiderCore

public struct HybridRouter: Sendable {
    let ledger: Ledger

    public init() throws { ledger = try Ledger() }

    public func call(_ call: Call) async throws -> Data {
        switch call.tool {
        case .status:
            do {
                return try JSONEncoder().encode(["tasks": ledger.records(call.taskID)])
            } catch CocoaError.fileReadNoSuchFile { throw ToolFailure.missing }
        case .pool, .dispatch, .followup:
            throw ToolFailure.unavailable
        }
    }
}

extension HybridRouter {
    public static func doctor() throws -> (data: Data, code: Int32) {
        let snapshot = ScreenLockSleepSnapshot.current()
        var report = snapshot.diagnostic
        let failure: AXFailure?
        if snapshot.isPasswordRequired() {
            failure = .screenLocked
            report["error"] = "screen_locked_or_unknown"
        } else if !geminiTrusted() {
            failure = .permissionDenied
            report["error"] = "accessibility_denied"
            report["repair"] = "在系统设置 → 隐私与安全性 → 辅助功能中授权当前 geminirider。重签名或更换路径后，移除旧条目并重新添加，再运行 doctor。"
        } else {
            failure = nil
        }
        if failure != .screenLocked {
            report["connected_folder_count"] = (try? ConnectedFolders().roots.count) as Any? ?? NSNull()
        }
        let code = Int32(failure?.rawValue ?? 0)
        report["exit"] = code
        return (try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), code)
    }
}
