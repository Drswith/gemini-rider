import Foundation
import GeminiRiderAX
import GeminiRiderCore

public struct Slot: Codable, Sendable {
    public let id: String
    let account: String
    let mount_dir: String
    var state = "idle"
    var task: UUID?
    var pid: pid_t?
    var elastic: Bool?
}

public struct PoolExhaustedError: Error {}
enum PoolError: Error { case unprepared, lostAffinity }

public actor SlotPoolActor {
    private let ledger: Ledger
    private var path: URL { ledger.root.appending(path: "conv_pool.json") }

    // Keep ownership evidence across temporary-state cleanup. Custom state directories stay isolated.
    private func catalog() throws -> URL {
        var dir = ledger.root
        if dir.path == "/tmp/geminirider-state" {
            dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/GeminiRider")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        return dir.appending(path: "managed-conversations.json")
    }

    static var limit: Int {
        max(1, min(8, Int(ProcessInfo.processInfo.environment["GEMINIRIDER_MAX_SLOTS"] ?? "") ?? 3))
    }

    public init(ledger: Ledger) { self.ledger = ledger }

    public func slots() throws -> [Slot] {
        do { return try JSONDecoder().decode([Slot].self, from: Data(contentsOf: path)) }
        catch CocoaError.fileReadNoSuchFile {
            do { return try JSONDecoder().decode([Slot].self, from: Data(contentsOf: catalog())) }
            catch CocoaError.fileReadNoSuchFile { return [] }
        }
    }

    private func save(_ slots: [Slot]) throws {
        let data = try JSONEncoder().encode(slots)
        try data.write(to: catalog(), options: .atomic)
        try data.write(to: path, options: .atomic)
    }

    // Mutations below are inside the same cross-process lock as the corresponding AX action.
    func add(id: String, account: String, root: URL, elastic: Bool = false) throws {
        var pool = try slots()
        guard !pool.contains(where: { $0.id == id && $0.account == account }) else { throw ToolFailure.conflict }
        pool.append(Slot(id: id, account: account, mount_dir: root.path, elastic: elastic))
        try save(pool)
    }

    func reserve(account: String, root: URL, task: UUID, preferred: String?) throws -> Slot {
        var pool = try slots()
        let matches = pool.indices.filter {
            pool[$0].account == account && pool[$0].mount_dir == root.path &&
                (preferred == nil || pool[$0].id == preferred) && pool[$0].state != "mount_mismatch"
        }
        guard !matches.isEmpty else { throw preferred == nil ? PoolError.unprepared : PoolError.lostAffinity }
        let index = matches.first { ["idle", "needs_check"].contains(pool[$0].state) }
            ?? matches.first { pool[$0].state == "standby" }
            ?? matches.first { pool[$0].pid.map { kill($0, 0) == -1 && errno == ESRCH } ?? false }
        guard let index else { throw PoolExhaustedError() }
        pool[index].state = "busy"
        pool[index].task = task
        pool[index].pid = getpid()
        try save(pool)
        return pool[index]
    }

    func release(_ slot: Slot, state: String = "idle") throws {
        var pool = try slots()
        guard let index = pool.firstIndex(where: { $0.id == slot.id && $0.task == slot.task }) else { return }
        var entry = pool.remove(at: index)
        entry.task = nil
        entry.pid = nil
        // Retire elastic capacity without deleting chats needed for followups.
        entry.state = state == "idle" && entry.elastic == true && pool.contains {
            $0.account == entry.account && $0.mount_dir == entry.mount_dir && $0.state != "mount_mismatch" && $0.elastic != true
        } ? "standby" : state
        pool.append(entry)
        try save(pool)
    }

    static func retry<T: Sendable>(alive: @Sendable () -> Bool,
                                   attempt: @Sendable () async throws -> T) async throws -> T {
        for index in 0...3 {
            try Task.checkCancellation()
            guard alive() else { throw UIError.appClosed }
            do { return try await attempt() }
            catch is PoolExhaustedError {
                guard index < 3 else { throw PoolExhaustedError() }
                try await Task.sleep(for: .milliseconds(100 << index))
            }
        }
        throw PoolExhaustedError()
    }
}
