import Foundation
import Testing
@testable import GeminiRiderCore

private func request(_ tool: String, _ args: String, id: Int = 1) -> String {
    #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"gemini_\#(tool)","arguments":\#(args)}}"#
}

@Test func textSchemaAndValidation() throws {
    for tool in [Tool.dispatch, .followup] {
        let schema = try #require(tool.schema["inputSchema"] as? [String: Any])
        let fields = try #require(schema["properties"] as? [String: [String: Any]])
        for key in tool == .dispatch ? ["project", "prompt", "model"] : ["prompt", "model"] {
            let field = try #require(fields[key])
            #expect(field["pattern"] == nil)
            #expect(field["minLength"] as? Int == 1)
            #expect(field["description"] as? String != nil)
        }
    }
    let path = "/tmp/项目 with spaces"
    let prompt = "  第一行\nReturn exactly R13-B.  "
    let dispatch = try #require(Call(tool: .dispatch, arguments: ["project": path, "prompt": prompt]))
    #expect(dispatch.project == path)
    #expect(dispatch.prompt == prompt)
    let follow = try #require(Call(tool: .followup, arguments: ["task_id": UUID().uuidString, "prompt": prompt]))
    #expect(follow.prompt == prompt)
}

@Test func protocolContract() async throws {
    let server = MCP { _ in Data("{}".utf8) }
    func response(_ line: String) async throws -> [String: Any] {
        let data = try await server.reply(line)
        return try JSONSerialization.jsonObject(with: #require(data)) as! [String: Any]
    }
    let notification = try await server.reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    #expect(notification == nil)
    let list = try await response(#"{"jsonrpc":"2.0","method":"tools/list","id":"list"}"#)
    let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]]
    #expect(tools?.count == 5)
    #expect(tools?.contains { $0["name"] as? String == "gemini_list_models" } == true)
    for line in [
        request("list_models", #"{"model":"x"}"#),
        request("dispatch", "{}"),
        request("dispatch", #"{"project":"relative/path","prompt":"x"}"#),
        request("dispatch", #"{"project":"/tmp\u0000bad","prompt":"x"}"#),
        request("dispatch", #"{"project":"/tmp","prompt":"x","model":" "}"#),
        request("followup", #"{"task_id":"\#(UUID().uuidString)","prompt":" \n\t"}"#),
        request("dispatch", #"{"project":"/tmp","prompt":" ","model":null}"#),
        request("dispatch", #"{"project":"/tmp","prompt":"x","route":"bad"}"#),
        request("followup", #"{"task_id":null,"prompt":"x"}"#),
        request("status", #"{"wait_seconds":true}"#),
        request("status", #"{"wait_seconds":-1}"#),
        request("status", #"{"task_id":"../x"}"#),
        request("pool_status", #"{"extra":null}"#),
        request("unknown", "{}"),
    ] {
        let result = try await response(line)
        #expect((result["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
    for line in [
        request("dispatch", #"{"project":"/tmp","prompt":"x","timeout":null,"model":null}"#),
        request("list_models", "{}"),
        request("status", #"{"task_id":null,"wait_seconds":null}"#),
    ] {
        let result = try await response(line)
        #expect(result["result"] != nil)
    }
}

@Test func concurrentMCP() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.path)
    let (lines, input) = AsyncStream<String>.makeStream()
    let (started, signal) = AsyncStream<Void>.makeStream()
    let server = MCP { call in
        if call.tool == .dispatch {
            try await ledger.withUILock {
                try ledger.save(Snapshot(state: .dispatching, channel: "app", project: "/tmp"))
                signal.yield()
                try await Task.sleep(for: .seconds(30))
            }
        }
        return try JSONEncoder().encode(["tasks": ledger.records(nil)])
    }
    let pipe = Pipe()
    let output = Output(pipe.fileHandleForWriting)
    let serving = Task { try await server.serve(lines, output: output) }
    defer { input.finish(); serving.cancel() }
    input.yield(request("dispatch", #"{"project":"/tmp","prompt":"slow"}"#, id: 0))
    for await _ in started { break }
    var samples: [Duration] = []
    var responses = pipe.fileHandleForReading.bytes.lines.makeAsyncIterator()
    for id in 1...200 {
        let start = ContinuousClock.now
        input.yield(request("status", "{}", id: id))
        input.yield(#"{"jsonrpc":"2.0","method":"ping","id":\#(-id)}"#)
        var ids: Set<Int> = []
        for _ in 0..<2 {
            let line = try await responses.next()
            let json = try JSONSerialization.jsonObject(with: Data(#require(line).utf8)) as! [String: Any]
            #expect(json["result"] != nil)
            let key = try #require(json["id"] as? Int)
            if key == id { samples.append(start.duration(to: .now)) }
            ids.insert(key)
        }
        #expect(ids == [id, -id])
    }
    input.finish()
    try await serving.value
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasSuffix(".ticket") })
    try await ledger.withUILock {}
    let p99 = samples.sorted()[197]
    print("status P99 (200 pairs):", p99)
    #expect(p99 < .milliseconds(20))
}

@Test func ledgerAndLock() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ledger = try Ledger(path: dir.path)
    let id = UUID()
    var record = Snapshot(task_id: id, pid: Int32.max, state: .running,
                          channel: "app", project: "/tmp", diagnostic: "")
    try ledger.save(record)
    #expect(try ledger.records(id).first?.state == .lost)
    record.state = .completed
    try ledger.save(record)
    #expect(try ledger.records(nil).first?.state == .completed)
    try Data().write(to: dir.appending(path: "000.ticket"))
    let marker = dir.appending(path: "exclusive")
    try await withThrowingDiscardingTaskGroup { group in
        for _ in 0..<5 {
            group.addTask {
                try await ledger.withUILock {
                    try Data().write(to: marker, options: .withoutOverwriting)
                    defer { try? FileManager.default.removeItem(at: marker) }
                    try await Task.sleep(for: .milliseconds(3))
                }
            }
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasSuffix(".ticket") })
}
