import Foundation
import GeminiRiderCore
import GeminiRiderAX
import GeminiRiderFS

extension HybridRouter {
    public func prepare(project: URL) async throws -> String {
        try await ledger.withUILock { [pool] in
            try await ScreenLockSleepSnapshot.withAwakeDisplay {
                let folders = try ConnectedFolders()
                guard let root = folders.root(for: project) else { throw UIError.mountMismatch }
                let id = try await GeminiUI.shared.prepare(root: root)
                try await pool.add(id: id, account: folders.userAlias, root: root)
                return id
            }
        }
    }

    func submit(_ record: Snapshot, project: URL, round: Round, model: String?) async throws -> (Slot, Delivery) {
        let pid = GeminiUI.pid
        return try await SlotPoolActor.retry(alive: { pid != nil && GeminiUI.pid == pid }) { [ledger, pool] in
            try await ledger.withUILock {
                try await ScreenLockSleepSnapshot.withAwakeDisplay {
                    let folders = try ConnectedFolders()
                    guard record.account == nil || record.account == folders.userAlias else { throw UIError.accountChanged }
                    guard let root = folders.root(for: project) else { throw UIError.mountMismatch }
                    let slot = try await pool.reserve(account: folders.userAlias, root: root,
                                                      task: record.task_id, preferred: record.conversation)
                    do {
                        let delivery = try await GeminiUI.shared.dispatch(conversation: slot.id, mount: root.lastPathComponent,
                                                                         text: round.instruction, model: model)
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
