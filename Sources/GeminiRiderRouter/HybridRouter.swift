import Foundation
import GeminiRiderCore

public struct HybridRouter: Sendable {
    let ledger: Ledger

    public init() throws { ledger = try Ledger() }

    public func call(_ call: Call) async throws -> Data {
        switch call.tool {
        case .status:
            do {
                return try JSONEncoder().encode(["tasks": ledger.records(call.taskID)])
            } catch CocoaError.fileReadNoSuchFile { throw ToolFailure.missing }
        case .pool, .dispatch, .followup:
            throw ToolFailure.unavailable
        }
    }
}
