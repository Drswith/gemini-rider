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
