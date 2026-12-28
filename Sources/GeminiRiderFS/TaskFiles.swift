import Foundation

public struct TaskFiles: Sendable {
    public let directory: URL
    public var brief: URL { directory.appending(path: "brief.md") }
    public var result: URL { directory.appending(path: "result.md") }

    public init(project: URL, id: UUID) {
        directory = project.appending(path: ".gemini-task").appending(path: id.uuidString)
    }
}
