import Foundation

public struct GitIgnore: Sendable {
    public let url: URL
    private let rule = ".gemini-task/"

    public init(url: URL) { self.url = url }

    public static func global() throws -> Self {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["config", "--global", "--path", "--get", "core.excludesFile"]
        let output = Pipe()
        git.standardOutput = output
        git.standardError = FileHandle.nullDevice
        try git.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        if git.terminationStatus == 0 && path.hasPrefix("/") { return Self(url: URL(fileURLWithPath: path)) }
        guard git.terminationStatus == 1 else { throw POSIXError(.EINVAL) }
        let env = ProcessInfo.processInfo.environment
        let base = env["XDG_CONFIG_HOME"] ?? (env["HOME"] ?? NSHomeDirectory()) + "/.config"
        return Self(url: URL(fileURLWithPath: base).appending(path: "git/ignore"))
    }

    public func containsRule() throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).map(String.init).last { $0 == rule || $0 == "!" + rule } == rule
    }

    public func install() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw fileError() }
        let file = FileHandle(fileDescriptor: fd)
        defer { try? file.close() }
        guard flock(fd, LOCK_EX) == 0 else { throw fileError() }
        if try !containsRule() { try file.write(contentsOf: Data("\n\(rule)\n".utf8)) }
    }
}
