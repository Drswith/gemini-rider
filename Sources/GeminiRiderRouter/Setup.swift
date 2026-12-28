import Foundation
import GeminiRiderFS

public enum Host: String, CaseIterable {
    case claude, antigravity, cursor, codex

    public func install(executable: String, home: URL, codexHome: URL? = nil) throws {
        let url: URL
        switch self {
        case .claude: url = home.appending(path: ".claude.json")
        case .antigravity: url = home.appending(path: ".gemini/config/mcp_config.json")
        case .cursor: url = home.appending(path: ".cursor/mcp.json")
        case .codex: url = (codexHome ?? home.appending(path: ".codex")).appending(path: "config.toml")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let path = url.resolvingSymlinksInPath()
        let old = fm.fileExists(atPath: path.path) ? try Data(contentsOf: path) : nil
        let data: Data
        do {
            if self == .codex {
                // Let Codex parse and edit a private copy so unrelated TOML stays intact.
                let temp = fm.temporaryDirectory.appending(path: UUID().uuidString)
                try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: temp) }
                let config = temp.appending(path: "config.toml")
                try old?.write(to: config)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = ["codex", "mcp", "add", "geminirider", "--", executable, "mcp"]
                process.environment = ProcessInfo.processInfo.environment.merging(["CODEX_HOME": temp.path]) { _, new in new }
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw POSIXError(.EINVAL) }
                data = try Data(contentsOf: config)
            } else {
                var root: [String: Any] = [:]
                if let old, !old.isEmpty {
                    guard let json = try JSONSerialization.jsonObject(with: old) as? [String: Any]
                    else { throw POSIXError(.EINVAL) }
                    root = json
                }
                guard var servers = (root["mcpServers"] ?? [:]) as? [String: Any] else { throw POSIXError(.EINVAL) }
                var entry = servers["geminirider"] as? [String: Any] ?? [:]
                entry["command"] = executable
                entry["args"] = ["mcp"]
                entry["disabled"] = self == .antigravity ? false : nil
                servers["geminirider"] = entry
                root["mcpServers"] = servers
                data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            }
        } catch {
            if old != nil { try fm.copyItem(at: path, to: path.appendingPathExtension("bak-\(UUID())")) }
            throw error
        }
        guard old != data else { return }
        if old != nil {
            guard try Data(contentsOf: path) == old else { throw POSIXError(.EBUSY) }
            try fm.copyItem(at: path, to: path.appendingPathExtension("bak-\(UUID())"))
        }
        let tmp = path.deletingLastPathComponent().appending(path: UUID().uuidString)
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw POSIXError(.EIO) }
        defer { unlink(tmp.path) }
        guard rename(tmp.path, path.path) == 0 else { throw POSIXError(.EIO) }
    }
}

extension HybridRouter {
    public static func setup(host: String) throws {
        let env = ProcessInfo.processInfo.environment
        let home = URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory())
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath().path else { throw POSIXError(.ENOENT) }
        let targets = Host.allCases.filter { host == "all" || host == $0.rawValue }
        guard !targets.isEmpty else { throw POSIXError(.EINVAL) }
        for target in targets {
            try target.install(executable: executable, home: home, codexHome: env["CODEX_HOME"].map { URL(fileURLWithPath: $0) })
        }
        try GitIgnore.global().install()
    }
}
