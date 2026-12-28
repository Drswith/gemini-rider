import Foundation
import Darwin

public enum Route: String, CaseIterable, Sendable {
    case appOnly = "app_only", autoFallback = "auto_fallback", headlessOnly = "headless_only"
}

public struct Snapshot: Codable, Sendable {
    public enum State: String, Codable, Sendable {
        case queued, dispatching, running, maybeSent = "MAYBE_SENT"
        case completed, failed, cancelled, timedOut = "timed_out", lost
    }

    public let task_id: UUID
    public let pid: pid_t
    public var state: State
    public var channel: String
    public var execution_backend: String?
    public var fallback_reason: String?
    public var sequence: Int?
    public var progress: String?
    public var bytes: Int?
    public var last_growth: Double?
    public var conversation: String?
    public var account: String?
    public var exit_code: Int?
    public var lock_snapshot: String?
    public let project: String
    public var diagnostic: String

    public init(task_id: UUID = UUID(), pid: pid_t = getpid(), state: State,
                channel: String, project: String, diagnostic: String = "") {
        self.task_id = task_id
        self.pid = pid
        self.state = state
        self.channel = channel
        self.project = project
        self.diagnostic = diagnostic
    }
}

public struct Ledger: Sendable {
    public let root: URL
    private let tasks: URL

    public init(path: String = ProcessInfo.processInfo.environment["GEMINIRIDER_STATE_DIR"]
                ?? "/tmp/geminirider-state") throws {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        root = URL(fileURLWithPath: path, isDirectory: true)
        tasks = root.appending(path: "tasks")
        for dir in [root, tasks] {
            if mkdir(dir.path, 0o700) != 0 && errno != EEXIST { throw failure() }
            var info = stat()
            guard lstat(dir.path, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0
            else { throw POSIXError(.EACCES) }
        }
    }

    public func save(_ record: Snapshot) throws {
        let destination = tasks.appending(path: record.task_id.uuidString + ".json")
        let temp = tasks.appending(path: UUID().uuidString + ".tmp")
        defer { unlink(temp.path) }
        try JSONEncoder().encode(record).write(to: temp, options: .withoutOverwriting)
        guard rename(temp.path, destination.path) == 0 else { throw failure() }
    }

    public func records(_ id: UUID?) throws -> [Snapshot] {
        let files = try id.map { [tasks.appending(path: $0.uuidString + ".json")] }
            ?? FileManager.default.contentsOfDirectory(at: tasks, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
        return try files.map { file in
            var record = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            if [.queued, .dispatching, .running, .maybeSent].contains(record.state),
               record.pid <= 0 || (kill(record.pid, 0) == -1 && errno == ESRCH) {
                record.state = .lost
                record.diagnostic = "owner_exited"
            }
            return record
        }
    }

    // Serialize ticket publication. A locked ticket remains live even across PID reuse.
    public func withUILock<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        let gate = try openLock(root.appending(path: "queue.lock"))
        defer { close(gate) }
        try await acquire(gate)
        let ticket = root.appending(path: String(format: "%020llu-%@.ticket",
            clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW), UUID().uuidString))
        let owner = try openLock(ticket)
        defer { unlink(ticket.path); close(owner) }
        try await acquire(owner)
        guard flock(gate, LOCK_UN) == 0 else { throw failure() }

        var delay = 1
        while try hasPredecessor(ticket) {
            try await Task.sleep(for: .milliseconds(delay))
            delay = min(delay * 2, 32)
        }
        let ui = try openLock(root.appending(path: "ui.lock"))
        defer { close(ui) }
        try await acquire(ui)
        try Task.checkCancellation()
        return try await body()
    }

    private func hasPredecessor(_ ticket: URL) throws -> Bool {
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path)
            where name.hasSuffix(".ticket") && name < ticket.lastPathComponent {
            let path = root.appending(path: name).path
            let fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                if errno == ENOENT { continue }
                throw failure()
            }
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                if errno == EWOULDBLOCK { return true }
                throw failure()
            }
            if unlink(path) != 0 && errno != ENOENT { throw failure() }
        }
        return false
    }
}

private func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

private func openLock(_ url: URL) throws -> Int32 {
    let fd = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw failure() }
    return fd
}

private func acquire(_ fd: Int32) async throws {
    var delay = 1
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        guard errno == EWOULDBLOCK else { throw failure() }
        try await Task.sleep(for: .milliseconds(delay))
        delay = min(delay * 2, 32)
    }
}
