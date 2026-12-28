import Foundation

public struct TaskFiles: Sendable {
    public let directory: URL
    public var brief: URL { directory.appending(path: "brief.md") }
    public var result: URL { directory.appending(path: "result.md") }

    public init(project: URL, id: UUID) {
        directory = project.appending(path: ".gemini-task").appending(path: id.uuidString)
    }

    public func prepare(_ text: String, sequence: Int = 0) throws -> Round {
        let parent = directory.deletingLastPathComponent()
        if mkdir(parent.path, 0o700) != 0 && errno != EEXIST { throw fileError() }
        try checkDirectory(parent)
        if sequence == 0 && mkdir(directory.path, 0o700) != 0 { throw fileError() }
        try checkDirectory(directory)
        let input = sequence == 0 ? brief : directory.appending(path: "followup-\(sequence).md")
        let history = sequence == 0 ? Data() : try read(result)
        let tmp = directory.appending(path: UUID().uuidString)
        try Data(text.utf8).write(to: tmp, options: .withoutOverwriting)
        defer { unlink(tmp.path) }
        guard link(tmp.path, input.path) == 0 else { throw fileError() }
        let instruction = """
        读取 \(input.path) 并执行。分阶段在同目录 result.md 末尾另起新行追加本轮结果，保留历史。
        未完成只写进度，全部完成后在末行单独写 DONE。不要在聊天中代替写文件。
        """
        return Round(files: self, instruction: instruction, history: history)
    }

    public func read(_ file: URL) throws -> Data {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw fileError() }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        return try handle.readToEnd() ?? Data()
    }
}

func checkDirectory(_ url: URL) throws {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid()
    else { throw POSIXError(.EACCES) }
}

func fileError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
