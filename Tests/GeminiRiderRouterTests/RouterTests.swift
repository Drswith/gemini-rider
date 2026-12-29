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

@Test func routes() throws {
    let configured = Headless(environment: ["GEMINI_API_KEY": "mock"])
    for route in Route.allCases {
        for previous: Backend? in [nil, .app, .api] {
            let choice = RouteDecision(policy: route, previous: previous, headless: configured)
            let useApp = route == .appOnly || (route == .autoFallback && previous != .api)
            #expect(choice.attemptApp == useApp)
            #expect(try choice.select(after: nil) == (useApp ? .app : .api))
            for reason in [Fallback.full, .locked, .closed] {
                if route == .appOnly {
                    #expect(throws: reason) { try choice.select(after: reason) }
                } else {
                    #expect(try choice.select(after: reason) == .api)
                }
            }
        }
    }
    let none = RouteDecision(policy: .autoFallback, previous: nil, headless: Headless(environment: [:]))
    #expect(throws: ToolFailure.unavailable) { try none.select(after: .locked) }
    let response = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"ok"}]}}]}"#
    #expect(try Headless.parse(Data(response.utf8)) == "ok")
    #expect(throws: POSIXError.self) { try Headless.parse(Data("{}".utf8)) }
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

@Test func mockHeadlessFollowup() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cli = dir.appending(path: "gemini")
    try Data("""
    #!/bin/sh
    body=$(cat)
    case "$body" in
      *"initial"*"first answer"*"second"*) echo 'second answer';;
      initial) echo 'first answer';;
      *) exit 2;;
    esac
    """.utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let router = HybridRouter(ledger: ledger, headless: Headless(environment: ["PATH": dir.path]))
    let call = try #require(Call(tool: .dispatch, arguments: ["project": dir.path, "prompt": "initial", "route": "headless_only"]))
    let initial = try await router.call(call, wait: true)
    let record = try JSONDecoder().decode(Snapshot.self, from: initial)
    #expect(record.state == .completed && record.execution_backend == "gemini_cli")
    let follow = try #require(Call(tool: .followup, arguments: ["task_id": record.task_id.uuidString, "prompt": "second", "route": "auto_fallback"]))
    let last = try await router.call(follow, wait: true)
    let result = try JSONDecoder().decode(Snapshot.self, from: last)
    #expect(result.task_id == record.task_id && result.state == .completed)
    #expect(result.progress?.contains("second answer") == true)
    let files = TaskFiles(project: dir, id: result.task_id)
    #expect(try String(contentsOf: files.result, encoding: .utf8).hasSuffix("second answer\n\nDONE\n"))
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

@Test func lockedFollowup() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let id = UUID()
    let files = TaskFiles(project: dir, id: id)
    _ = try files.prepare("original job")
    try Data("previous reply\nDONE\n".utf8).write(to: files.result)
    var record = Snapshot(task_id: id, state: .completed, channel: "gemini_app", project: dir.path)
    record.execution_backend = record.channel
    try ledger.save(record)
    let locked = ScreenLockSleepSnapshot(screenLocked: true, displayAsleep: true, lockUI: true,
                                         keybag: 1, saver: false, remaining: 0)
    let cli = dir.appending(path: "gemini")
    try Data("""
    #!/bin/sh
    case "$(cat)" in
      *"original job"*"previous reply"*"carry on"*) echo 'resumed';;
      *) exit 2;;
    esac
    """.utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let router = HybridRouter(ledger: ledger, headless: Headless(environment: ["PATH": dir.path]), screen: { locked })
    let follow = try #require(Call(tool: .followup, arguments: ["task_id": id.uuidString, "prompt": "carry on", "route": "auto_fallback"]))
    let response = try await router.call(follow, wait: true)
    let last = try JSONDecoder().decode(Snapshot.self, from: response)
    #expect(last.state == .completed && last.execution_backend == "gemini_cli")
    #expect(last.fallback_reason == "screen_locked_password_required")
    #expect(last.progress?.contains("resumed") == true)
    let unconfigured = HybridRouter(ledger: ledger, headless: Headless(environment: [:]), screen: { locked })
    for route in ["app_only", "auto_fallback"] {
        let call = try #require(Call(tool: .dispatch, arguments: ["project": dir.path, "prompt": "blocked", "route": route]))
        let start = ContinuousClock.now
        let result = try await unconfigured.call(call, wait: true)
        let denial = try JSONDecoder().decode(Snapshot.self, from: result)
        #expect(start.duration(to: .now) < .milliseconds(100))
        #expect(denial.state == .failed && denial.exit_code == 11)
        #expect(denial.diagnostic.contains("screen_locked_password_required"))
        #expect(denial.diagnostic.contains("headless_unconfigured") == (route == "auto_fallback"))
    }
}

@Test func cancelHeadlessChild() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cli = dir.appending(path: "gemini")
    try Data("#!/bin/sh\ntrap '' TERM\ncat >/dev/null\necho $$ > pid\nexec /bin/sleep 10\n".utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let ledger = try Ledger(path: dir.appending(path: "state").path)
    let router = HybridRouter(ledger: ledger, headless: Headless(environment: ["PATH": dir.path]))
    let call = try #require(Call(tool: .dispatch, arguments: ["project": dir.path, "prompt": "test", "timeout": 1, "route": "headless_only"]))
    let start = ContinuousClock.now
    let data = try await router.call(call, wait: true)
    let record = try JSONDecoder().decode(Snapshot.self, from: data)
    #expect(record.state == .timedOut)
    #expect(start.duration(to: .now) < .seconds(5))
    let raw = try String(contentsOf: dir.appending(path: "pid"), encoding: .utf8)
    let pid = try #require(pid_t(raw.trimmingCharacters(in: .newlines)))
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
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
