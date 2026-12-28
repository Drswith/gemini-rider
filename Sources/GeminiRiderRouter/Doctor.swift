import Foundation
import GeminiRiderAX
import GeminiRiderFS

extension HybridRouter {
    public static func doctor() throws -> (data: Data, code: Int32) {
        let snapshot = ScreenLockSleepSnapshot.current()
        var report = snapshot.diagnostic
        report["arch"] = "arm64"
        let headless = Headless()
        report["gemini_cli"] = headless.executable != nil
        report["gemini_api_key"] = headless.key != nil
        report["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        report["gemini_version"] = Bundle(path: "/Applications/Gemini.app")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "missing"
        let trusted = geminiTrusted()
        report["ax_trusted"] = trusted
        let failure: AXFailure?
        if snapshot.isPasswordRequired() {
            failure = .screenLocked
            report["error"] = "screen_locked_or_unknown"
        } else if !trusted {
            failure = .permissionDenied
            report["error"] = "accessibility_denied"
            report["repair"] = "在系统设置 → 隐私与安全性 → 辅助功能中授权当前 geminirider。重签名或更换路径后，移除旧条目并重新添加，再运行 doctor。"
        } else {
            failure = nil
        }
        if failure != .screenLocked {
            let folders = try? ConnectedFolders()
            report["connected_folder_count"] = folders?.roots.count as Any? ?? NSNull()
            report["active_user_alias"] = folders?.userAlias as Any? ?? NSNull()
            report["connected_folders"] = folders?.roots.map(\.path).sorted() ?? []
            report["git_ignored"] = (try? GitIgnore.global().containsRule()) ?? false
            if folders?.roots.isEmpty != false { report["folder_repair"] = "Gemini → 设置 → 关联的文件夹 → 添加项目目录" }
        }
        let code = Int32(failure?.rawValue ?? 0)
        report["exit"] = code
        return (try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), code)
    }
}
