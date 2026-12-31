import Foundation
import GeminiRiderCore
import GeminiRiderAX
import GeminiRiderFS

struct FolderRequired: Error, CustomStringConvertible {
    let path: String
    var description: String {
        "folder_not_connected: 请在 Gemini.app → 设置 → 任务 → 关联的文件夹中添加 " + path +
        " 或其可信父目录，完成一次授权后重新派发。"
    }
}

extension HybridRouter {
    public func prepare(project: URL) async throws -> String {
        try await ledger.withUILock { [pool] in
            try await ScreenLockSleepSnapshot.withAwakeDisplay {
                let folders = try ConnectedFolders()
                guard let root = folders.root(for: project) else { throw FolderRequired(path: project.path) }
                let id = try await GeminiUI.shared.prepare(root: root)
                try await pool.add(id: id, account: folders.userAlias, root: root)
                return id
            }
        }
    }

    func submit(_ record: Snapshot, project: URL, round: Round, model: String?, resumeDraft: Bool) async throws -> (Slot, Delivery) {
        let pid = GeminiUI.pid
        return try await SlotPoolActor.retry(alive: { pid != nil && GeminiUI.pid == pid }) { [ledger, pool] in
            try await ledger.withUILock {
                try await ScreenLockSleepSnapshot.withAwakeDisplay {
                    let folders = try ConnectedFolders()
                    guard record.account == nil || record.account == folders.userAlias else { throw UIError.accountChanged }
                    guard let root = folders.root(for: project) else { throw FolderRequired(path: project.path) }
                    let account = folders.userAlias
                    let slot: Slot
                    do {
                        slot = try await pool.reserve(account: account, root: root, task: record.task_id,
                                                      preferred: record.conversation)
                    } catch where error is PoolExhaustedError || error as? PoolError == .unprepared {
                        guard record.conversation == nil, record.sequence == 0 else { throw error }
                        let count = try await pool.slots().filter {
                            $0.account == account && $0.mount_dir == root.path && $0.state != "mount_mismatch"
                        }.count
                        guard count < SlotPoolActor.limit else { throw error }
                        let id = try await GeminiUI.shared.prepare(root: root)
                        guard try ConnectedFolders().userAlias == account else { throw UIError.accountChanged }
                        try await pool.add(id: id, account: account, root: root, elastic: count > 0)
                        slot = try await pool.reserve(account: account, root: root, task: record.task_id, preferred: id)
                    }
                    do {
                        let delivery = try await GeminiUI.shared.dispatch(conversation: slot.id, mount: root.lastPathComponent,
                                                                         text: round.instruction, model: model, resumeDraft: resumeDraft)
                        return (slot, delivery)
                    } catch {
                        let failure = error as? UIError
                        let quarantine = failure == .mountMismatch || failure == .missingConversation
                        try await pool.release(slot, state: quarantine ? "mount_mismatch" : "needs_check")
                        if failure == .busy { throw PoolExhaustedError() }
                        throw error
                    }
                }
            }
        }
    }
}
