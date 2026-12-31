import Foundation
import Testing
import Synchronization
@testable import GeminiRiderAX
import GeminiRiderCore
import GeminiRiderFS
@testable import GeminiRiderRouter

private func temp() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func leaseAndQuit() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pool = SlotPoolActor(ledger: try Ledger(path: dir.appending(path: "state").path))
    try await pool.add(id: "one", account: "A", root: dir)
    try await pool.add(id: "two", account: "B", root: dir)
    let slot = try await pool.reserve(account: "A", root: dir, task: UUID(), preferred: nil)
    await #expect(throws: PoolExhaustedError.self) {
        try await pool.reserve(account: "A", root: dir, task: UUID(), preferred: nil)
    }
    try await pool.release(slot, state: "mount_mismatch")
    await #expect(throws: PoolError.unprepared) {
        try await pool.reserve(account: "A", root: dir, task: UUID(), preferred: nil)
    }
    let calls = Mutex(0)
    await #expect(throws: UIError.appClosed) {
        try await SlotPoolActor.retry(alive: { false }) { calls.withLock { $0 += 1 } }
    }
    #expect(calls.withLock { $0 } == 0)
    await #expect(throws: PoolExhaustedError.self) {
        try await SlotPoolActor.retry(alive: { true }) {
            calls.withLock { $0 += 1 }
            throw PoolExhaustedError()
        }
    }
    #expect(calls.withLock { $0 } == 4)
}

@Test func mergeHosts() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: ".claude.json")
    try Data(#"{"mcpServers":{"keep":{"command":"existing"}},"setting":true}"#.utf8).write(to: file)
    for _ in 0..<2 { try Host.claude.install(executable: "/path with space/tool", home: dir) }
    let merged = try String(contentsOf: file, encoding: .utf8)
    #expect(merged.contains("existing") && merged.contains("/path with space/tool"))
    try Data("broken".utf8).write(to: file)
    #expect(throws: (any Error).self) { try Host.claude.install(executable: "/other", home: dir) }
    #expect(try String(contentsOf: file, encoding: .utf8) == "broken")
}

private let locked = ScreenLockSleepSnapshot(screenLocked: true, displayAsleep: true, lockUI: true,
                                            keybag: 1, saver: false, remaining: 0)
private let unlocked = ScreenLockSleepSnapshot(screenLocked: false, displayAsleep: false, lockUI: false,
                                              keybag: 0, saver: false, remaining: nil)

@Test func desktopOnly() {
    for route in ["headless_only", "auto_fallback"] {
        #expect(Call(tool: .dispatch, arguments: ["project": "/tmp", "prompt": "x", "route": route]) == nil)
        #expect(Call(tool: .followup, arguments: ["task_id": UUID().uuidString, "prompt": "x", "route": route]) == nil)
    }
    #expect(Call(tool: .dispatch, arguments: ["project": "/tmp", "prompt": "x", "route": "app_only"]) != nil)
}

@Test func unlockBeforeSubscription() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let reads = Mutex(0)
    let router = HybridRouter(ledger: ledger, screen: {
        reads.withLock { count in
            count += 1
            return count == 1 ? locked : unlocked
        }
    })
    let record = Snapshot(state: .queued, channel: "pending", project: dir.path)
    let attempts = Mutex(0)
    let result = try await router.sendWhenUnlocked(record, deadline: .now + .seconds(1)) { pending, _ in
        #expect(pending.task_id == record.task_id)
        #expect(pending.lock_snapshot != nil)
        attempts.withLock { $0 += 1 }
        return Delivery.maybeSent
    }
    #expect(result == .maybeSent)
    #expect(attempts.withLock { $0 } == 1)
}

@Test func relockBeforePress() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let router = HybridRouter(ledger: ledger, screen: { unlocked })
    let record = Snapshot(state: .queued, channel: "pending", project: dir.path)
    let passes = Mutex(0)
    let presses = Mutex(0)
    let result = try await router.sendWhenUnlocked(record, deadline: .now + .seconds(1)) { pending, _ in
        #expect(pending.task_id == record.task_id)
        let pass = passes.withLock { $0 += 1; return $0 }
        if pass <= 2 { throw locked }
        presses.withLock { $0 += 1 }
        return Delivery.sent
    }
    #expect(result == .sent)
    #expect(presses.withLock { $0 } == 1)
}

@Test func lockedFollowup() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let id = UUID()
    let files = TaskFiles(project: dir, id: id)
    _ = try files.prepare("original job")
    try Data("previous reply\nDONE\n".utf8).write(to: files.result)
    var record = Snapshot(task_id: id, state: .completed, channel: "gemini_app", project: dir.path)
    record.conversation = "original"
    try ledger.save(record)
    let router = HybridRouter(ledger: ledger, screen: { locked })
    let follow = try #require(Call(tool: .followup, arguments: ["task_id": id.uuidString, "prompt": "carry on"]))
    _ = try await router.call(follow)
    let limit = ContinuousClock.now + .seconds(2)
    while try ledger.records(id).first?.state != .waitingForUnlock && ContinuousClock.now < limit {
        try await Task.sleep(for: .milliseconds(10))
    }
    let parked = try #require(ledger.records(id).first)
    #expect(parked.state == .waitingForUnlock)
    #expect(parked.sequence == 1 && parked.conversation == "original")
    await #expect(throws: ToolFailure.notComplete) { try await router.call(follow) }
    await router.shutdown()
    #expect(try ledger.records(id).first?.state == .cancelled)
    #expect(try String(contentsOf: files.result, encoding: .utf8) == "previous reply\nDONE\n")
}

@Test func lockTimeout() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let router = HybridRouter(ledger: ledger, screen: { locked })
    let call = try #require(Call(tool: .dispatch, arguments: ["project": dir.path, "prompt": "test", "timeout": 1]))
    let data = try await router.call(call, wait: true)
    let record = try JSONDecoder().decode(Snapshot.self, from: data)
    #expect(record.state == .timedOut)
    #expect(record.channel == "pending" && record.conversation == nil)
    #expect(!FileManager.default.fileExists(atPath: TaskFiles(project: dir, id: record.task_id).result.path))
}

@Test func restoreManagedAndRetireElastic() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let pool = SlotPoolActor(ledger: ledger)
    try await pool.add(id: "primary", account: "A", root: dir)
    let first = try await pool.reserve(account: "A", root: dir, task: UUID(), preferred: nil)
    try await pool.add(id: "extra", account: "A", root: dir, elastic: true)
    let extra = try await pool.reserve(account: "A", root: dir, task: UUID(), preferred: nil)
    #expect(extra.id == "extra")
    try await pool.release(extra, state: "idle")
    try await pool.release(first, state: "idle")
    try FileManager.default.removeItem(at: ledger.root.appending(path: "conv_pool.json"))
    let restored = SlotPoolActor(ledger: ledger)
    #expect(try await restored.slots().first?.state == "standby")
    await #expect(throws: PoolError.unprepared) {
        try await restored.reserve(account: "B", root: dir, task: UUID(), preferred: nil)
    }
    await #expect(throws: PoolError.lostAffinity) {
        try await restored.reserve(account: "A", root: dir.appending(path: "other"), task: UUID(), preferred: "extra")
    }
    let next = try await restored.reserve(account: "A", root: dir, task: UUID(), preferred: nil)
    #expect(next.id == first.id)
    let follow = try await restored.reserve(account: "A", root: dir, task: UUID(), preferred: extra.id)
    #expect(follow.id == extra.id)
}

@Test func additionalHosts() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let tool = "/tools with spaces/geminirider"
    for (host, path, existing) in [
        (Host.opencode, ".config/opencode/opencode.json", #"{"mcp":{"servers":{"existing":{}}}}"#),
        (.pi, ".pi/agent/mcp.json", #"{"mcpServers":{"existing":{}}}"#),
        (.dsh, ".dsh/cordis.patch.yml", "- id: existing\n  config: {}\n")
    ] {
        let file = dir.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(existing.utf8).write(to: file)
        try host.install(executable: tool, home: dir)
        let first = try String(contentsOf: file, encoding: .utf8)
        #expect(first.contains("existing") && first.contains(tool))
        try host.install(executable: tool, home: dir)
        #expect(try String(contentsOf: file, encoding: .utf8) == first)
        if host == .dsh {
            #expect(first.contains("dsh-mcp-client"))
        } else {
            let root = try #require(JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
            let section = root["mcp"] as? [String: Any]
            let servers = (section?["servers"] ?? root["mcpServers"]) as? [String: Any]
            let entry = try #require(servers?["geminirider"] as? [String: Any])
            if host == .opencode { #expect(entry["command"] as? [String] == [tool, "mcp"]) }
            if host == .pi { #expect(entry["exposure"] as? String == "direct") }
        }
    }
}
