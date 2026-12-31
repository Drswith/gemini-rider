import Foundation
import GeminiRiderCore
import GeminiRiderAX
import GeminiRiderFS

public actor HybridRouter {
    let ledger: Ledger
    let pool: SlotPoolActor
    let screen: @Sendable () -> ScreenLockSleepSnapshot
    private var jobs: [UUID: Task<Void, Error>] = [:]
    private var progress: [UUID: ProgressSnapshot] = [:]
    private var waiters: [UUID: [UUID: AsyncStream<Void>.Continuation]] = [:]

    public init() throws {
        let ledger = try Ledger()
        self.init(ledger: ledger)
    }

    init(ledger: Ledger,
         screen: @escaping @Sendable () -> ScreenLockSleepSnapshot = ScreenLockSleepSnapshot.current) {
        self.screen = screen
        self.ledger = ledger
        pool = SlotPoolActor(ledger: ledger)
    }

    // Read on each request so GUI hosts do not need a shell profile or a restart.
    private static var modelFile: URL {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appending(path: "Library/Application Support/GeminiRider/default-model")
    }

    public static var defaultModel: String? {
        let env = ProcessInfo.processInfo.environment["GEMINIRIDER_DEFAULT_MODEL"]
        let value = (env ?? (try? String(contentsOf: modelFile, encoding: .utf8)))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value == "" ? nil : value
    }

    public static func setDefaultModel(_ name: String) throws {
        let file = modelFile
        if name == "--clear" {
            guard unlink(file.path) == 0 || errno == ENOENT else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return
        }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("-"), value.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw POSIXError(.EINVAL) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try Data(value.utf8).write(to: file, options: .atomic)
    }

    public func shutdown() async {
        let pending = Array(jobs.values)
        for task in pending { task.cancel() }
        for task in pending { _ = await task.result }
    }

    private func snapshots(_ id: UUID?) throws -> [Snapshot] {
        do {
            return try ledger.records(id).map { record in
                var result = record
                if let latest = progress[record.task_id] {
                    result.progress = latest.text
                    result.bytes = latest.bytes
                    result.last_growth = latest.updated
                }
                return result
            }
        } catch CocoaError.fileReadNoSuchFile { throw ToolFailure.missing }
    }

    private func update(_ id: UUID, _ data: ProgressSnapshot) {
        progress[id] = data
        for sink in waiters[id]?.values ?? [:].values { sink.finish() }
    }

    public func call(_ call: Call, wait: Bool = false) async throws -> Data {
        switch call.tool {
        case .status:
            if let id = call.taskID, call.waitSeconds > 0, jobs[id] != nil {
                let token = UUID()
                let (stream, sink) = AsyncStream<Void>.makeStream()
                waiters[id, default: [:]][token] = sink
                let timer = Task {
                    try await Task.sleep(for: .seconds(call.waitSeconds))
                    sink.finish()
                }
                defer { timer.cancel(); waiters[id]?[token] = nil }
                for await _ in stream { break }
            }
            return try JSONEncoder().encode(["tasks": snapshots(call.taskID)])
        case .models:
            let names: [String]
            do {
                names = try await ledger.withUILock {
                    try await ScreenLockSleepSnapshot.withAwakeDisplay { try await GeminiUI.shared.models() }
                }
            } catch AXFailure.permissionDenied { throw ToolFailure.permissionDenied }
            catch UIError.appClosed { throw ToolFailure.closed }
            catch UIError.modelRestoreFailed { throw ToolFailure.restoreFailed }
            catch is ScreenLockSleepSnapshot { throw ToolFailure.locked }
            catch is UIError { throw ToolFailure.modelsUnavailable }
            return try JSONSerialization.data(withJSONObject: [
                "models": names, "current": names.first ?? "", "default": Self.defaultModel ?? ""
            ])
        case .pool:
            let alias = try ConnectedFolders().userAlias
            return try JSONEncoder().encode(["slots": await pool.slots().filter { $0.account == alias }])
        case .dispatch, .followup:
            let previous = try call.taskID.flatMap { try snapshots($0).first }
            if let previous, previous.state != .completed || previous.channel != "gemini_app" || jobs[previous.task_id] != nil {
                throw ToolFailure.notComplete
            }
            let id = previous?.task_id ?? UUID()
            guard let path = previous?.project ?? call.project, let prompt = call.prompt else { throw ToolFailure.invalidDirectory }
            let project = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard (try? project.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw ToolFailure.invalidDirectory
            }
            let files = TaskFiles(project: project, id: id)
            let seq = previous.map { ($0.sequence ?? 0) + 1 } ?? 0
            let round: Round
            do { round = try files.prepare(prompt, sequence: seq) }
            catch POSIXError.EEXIST { throw ToolFailure.conflict }
            var initial = Snapshot(task_id: id, state: .queued, channel: "pending", project: project.path)
            initial.sequence = seq
            initial.conversation = previous?.conversation
            initial.account = previous?.account
            try ledger.save(initial)
            progress[id] = nil
            let job = Task { [initial] in
                try await self.run(call, initial: initial, round: round, project: project)
            }
            jobs[id] = job
            if wait {
                try await job.value
                return try JSONEncoder().encode(snapshots(id).first)
            }
            return try JSONEncoder().encode(initial)
        }
    }

    private func run(_ call: Call, initial: Snapshot, round: Round, project: URL) async throws {
        let id = initial.task_id
        defer {
            jobs[id] = nil
            waiters.removeValue(forKey: id)?.values.forEach { $0.finish() }
            if progress.count > 100 { progress = progress.filter { jobs[$0.key] != nil } }
        }
        var record = initial
        var lease: Slot?
        var reusable = false
        let deadline = ContinuousClock.now + .seconds(call.timeout)
        let timer = Task { [weak self] in
            try await Task.sleep(until: deadline, clock: .continuous)
            await self?.cancel(id)
        }
        defer { timer.cancel() }
        do {
            let (slot, delivery) = try await sendWhenUnlocked(initial, deadline: deadline) { pending, resumeDraft in
                try await GeminiUI.shared.waitForHiddenWindow(until: deadline) { [ledger] in
                    var waiting = initial
                    waiting.state = .dispatching
                    waiting.diagnostic = "waiting_for_window"
                    try ledger.save(waiting)
                }
                return try await self.submit(pending, project: project, round: round,
                                             model: call.model ?? Self.defaultModel, resumeDraft: resumeDraft)
            }
            // The send attempt is irreversible, including MAYBE_SENT. Never re-enter the gate.
            lease = slot
            record.account = slot.account
            record.conversation = slot.id
            record.state = delivery == .sent ? .running : .maybeSent
            record.channel = "gemini_app"
            record.execution_backend = record.channel
            try ledger.save(record)
            try await watch(round, slot: slot, deadline: deadline)
            if !screen().isPasswordRequired() {
                reusable = (try? await GeminiUI.shared.waitForIdle(conversation: slot.id)) == true
            }
            record.state = .completed
        } catch {
            record.state = ContinuousClock.now >= deadline || (error as? POSIXError)?.code == .ETIMEDOUT
                || (error as? UIError) == .windowTimeout
                ? .timedOut : Task.isCancelled ? .cancelled : .failed
            switch error {
            case let folder as FolderRequired:
                record.exit_code = 13
                record.diagnostic = folder.description
            case UIError.windowTimeout: record.diagnostic = UIError.windowTimeout.rawValue
            case let failure as AXFailure:
                record.exit_code = failure.rawValue
                record.diagnostic = String(describing: failure)
            case let model as ModelUnavailable: record.diagnostic = "available_models: " + model.options.joined(separator: ", ")
            case is PoolExhaustedError: record.diagnostic = "pool_all_busy"
            case UIError.appClosed: record.diagnostic = "app_closed"
            case is ScreenLockSleepSnapshot: record.diagnostic = "screen_locked_or_unknown"
            default: record.diagnostic = String(describing: error)
            }
        }
        if let lease {
            let release = Task { [ledger, pool, reusable] in
                try await ledger.withUILock { try await pool.release(lease, state: reusable ? "idle" : "needs_check") }
            }
            do { try await release.value } catch { record.diagnostic += " slot_release_failed" }
        }
        if let latest = progress[id] {
            record.bytes = latest.bytes
            record.last_growth = latest.updated
        }
        try ledger.save(record)
    }

    func sendWhenUnlocked<T: Sendable>(_ initial: Snapshot, deadline: ContinuousClock.Instant,
                                        send: (Snapshot, Bool) async throws -> T) async throws -> T {
        var record = initial
        var resumeDraft = false
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            do {
                let snapshot = screen()
                if snapshot.confirmedPasswordLock { throw snapshot }
                record.state = .dispatching
                try ledger.save(record)
                do { return try await send(record, resumeDraft) }
                catch let draft as LockedDraft {
                    record.conversation = draft.conversation
                    resumeDraft = true
                    throw draft.lock
                }
            } catch let lock as ScreenLockSleepSnapshot where lock.confirmedPasswordLock {
                // submit has unwound the UI lock and any lease before sleeping.
                record.state = .waitingForUnlock
                record.lock_snapshot = String(decoding: try JSONSerialization.data(withJSONObject: lock.diagnostic), as: UTF8.self)
                try ledger.save(record)
                waiters[initial.task_id]?.values.forEach { $0.finish() }
                try await ScreenLockSleepSnapshot.waitForUnlock(until: deadline, read: screen)
            }
        }
    }

    private func cancel(_ id: UUID) { jobs[id]?.cancel() }

    private func watch(_ round: Round, slot: Slot, deadline: ContinuousClock.Instant) async throws {
        let events = try await GeminiUI.shared.events()
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await round.watch(timeout: ContinuousClock.now.duration(to: deadline)) { value in
                    if let id = slot.task { await self.update(id, value) }
                }
            }
            group.addTask {
                for await event in events {
                    if event == .terminated { throw UIError.appClosed }
                    try Task.checkCancellation()
                    guard event == .layout, !ScreenLockSleepSnapshot.current().isPasswordRequired(), let id = slot.task else { continue }
                    await GeminiUI.shared.handleCard(conversation: slot.id, mount: URL(fileURLWithPath: slot.mount_dir).lastPathComponent,
                                                      account: slot.account, task: id)
                }
                try Task.checkCancellation()
                throw UIError.appClosed
            }
            try await group.next()
        }
    }
}
