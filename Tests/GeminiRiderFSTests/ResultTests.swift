import Foundation
import Testing
import GeminiRiderFS

private func workspace() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func append(_ text: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

@Test func incremental() async throws {
    let dir = try workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = TaskFiles(project: dir, id: UUID())
    let round = try files.prepare("first")
    #expect(throws: POSIXError.self) { try files.prepare("other") }
    let (events, sender) = AsyncStream<ProgressSnapshot>.makeStream()
    let listener = Task {
        defer { sender.finish() }
        try await round.watch(timeout: .seconds(10)) { sender.yield($0) }
    }
    defer { listener.cancel() }
    var next = events.makeAsyncIterator()
    try await Task.sleep(for: .milliseconds(20))
    var samples: [Duration] = []
    var text = ""
    for i in 0..<200 {
        let start = ContinuousClock.now
        if i.isMultiple(of: 5) {
            text = "阶段 \(i) NOT_DONE\n"
            try Data(text.utf8).write(to: files.result, options: .atomic)
        } else {
            text += "more\n"
            try append("more\n", to: files.result)
        }
        let update = await next.next()
        samples.append(start.duration(to: .now))
        let snapshot = try #require(update)
        #expect(!snapshot.done && snapshot.text == text && snapshot.bytes == text.utf8.count)
    }
    try append("DONE\r\n", to: files.result)
    let final = await next.next()
    #expect(final?.done == true)
    try await listener.value
    let p99 = samples.sorted()[197]
    print("result event P99 (200 writes)", p99)
    #expect(p99 < .milliseconds(30))
}

@Test func followup() async throws {
    let dir = try workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = TaskFiles(project: dir, id: UUID())
    _ = try files.prepare("first")
    let old = Data("first\nDONE\n".utf8)
    try old.write(to: files.result)
    let round = try files.prepare("second", sequence: 1)
    let task = Task {
        try await round.watch(timeout: .seconds(2)) {
            #expect($0.text == "second\nDONE")
        }
    }
    try await Task.sleep(for: .milliseconds(20))
    try old.write(to: files.result, options: .atomic)
    try await Task.sleep(for: .milliseconds(20))
    try append("second\nDONE", to: files.result)
    try await task.value
    let third = try files.prepare("third", sequence: 2)
    do {
        try await third.watch(timeout: .milliseconds(30)) { _ in Issue.record("replayed history") }
        Issue.record("accepted old DONE")
    } catch POSIXError.ETIMEDOUT {}
}

@Test func ignoreRule() throws {
    let dir = try workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let ignore = GitIgnore(url: dir.appending(path: "ignore"))
    try Data("other".utf8).write(to: ignore.url)
    try ignore.install()
    try ignore.install()
    #expect(try String(contentsOf: ignore.url, encoding: .utf8) == "other\n.gemini-task/\n")
}
