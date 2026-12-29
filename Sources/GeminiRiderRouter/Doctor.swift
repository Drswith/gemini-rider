import Foundation
import GeminiRiderCore
import GeminiRiderAX
import GeminiRiderFS

extension HybridRouter {
    public static func doctor() async throws -> (data: Data, code: Int32) {
        let snapshot = ScreenLockSleepSnapshot.current()
        var report = snapshot.diagnostic
        report["desktop_default_model"] = defaultModel as Any? ?? NSNull()
        report["max_auto_slots_per_root"] = SlotPoolActor.limit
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
            report["repair"] = "检查系统设置 → 隐私与安全性 → 辅助功能。macOS 可能将权限归属到启动 MCP 的宿主或终端，请在原宿主中复检。"
        } else {
            failure = nil
        }
        if failure != .screenLocked {
            let folders = try? ConnectedFolders()
            report["connected_folder_count"] = folders?.roots.count as Any? ?? NSNull()
            report["active_user_alias"] = folders?.userAlias as Any? ?? NSNull()
            report["connected_folders"] = folders?.roots.map(\.path).sorted() ?? []
            if let folders {
                do {
                    let slots = try await SlotPoolActor(ledger: Ledger()).slots()
                    report["pool_states"] = Dictionary(grouping: slots.filter { $0.account == folders.userAlias }, by: \.state).mapValues(\.count)
                } catch { report["pool_error"] = String(describing: error) }
            }
            report["git_ignored"] = (try? GitIgnore.global().containsRule()) ?? false
            if folders?.roots.isEmpty != false { report["folder_repair"] = "Gemini → 设置 → 关联的文件夹 → 添加项目目录" }
        }
        let code = Int32(failure?.rawValue ?? 0)
        report["exit"] = code
        return (try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), code)
    }
}
