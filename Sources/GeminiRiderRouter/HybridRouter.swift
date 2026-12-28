import Foundation
import GeminiRiderCore
import GeminiRiderAX
import GeminiRiderFS

public actor HybridRouter {
    let ledger: Ledger
    let pool: SlotPoolActor
    private var jobs: [UUID: Task<Void, Error>] = [:]
    private var progress: [UUID: ProgressSnapshot] = [:]
    private var waiters: [UUID: [UUID: AsyncStream<Void>.Continuation]] = [:]

    public init() throws {
        let ledger = try Ledger()
        self.ledger = ledger
        pool = SlotPoolActor(ledger: ledger)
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
        case .pool:
            let alias = try ConnectedFolders().userAlias
            return try JSONEncoder().encode(["slots": await pool.slots().filter { $0.account == alias }])
        case .dispatch, .followup:
            guard call.route == .appOnly else { throw ToolFailure.unavailable }
            let previous = try call.taskID.flatMap { try snapshots($0).first }
            if let previous, previous.state != .completed || jobs[previous.task_id] != nil {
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
            record.state = .dispatching
            try ledger.save(record)
            let (slot, delivery) = try await submit(initial, project: project, round: round, model: call.model)
            lease = slot
            record.account = slot.account
            record.conversation = slot.id
            record.state = delivery == .sent ? .running : .maybeSent
            record.channel = "gemini_app"
            try ledger.save(record)
            try await watch(round, slot: slot, deadline: deadline)
            reusable = (try? await GeminiUI.shared.waitForIdle(conversation: slot.id)) == true
            record.state = .completed
        } catch {
            record.state = ContinuousClock.now >= deadline || (error as? POSIXError)?.code == .ETIMEDOUT
                ? .timedOut : Task.isCancelled ? .cancelled : .failed
            switch error {
            case let failure as AXFailure:
                record.exit_code = failure.rawValue
                record.diagnostic = String(describing: failure)
            case let model as ModelUnavailable: record.diagnostic = "available_models: " + model.options.joined(separator: ", ")
            case is PoolExhaustedError: record.diagnostic = "pool_all_busy"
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
                    guard event == .layout, let id = slot.task else { continue }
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
