import Foundation
import GeminiRiderCore
import GeminiRiderRouter

#if !arch(arm64)
#error("GeminiRider requires Apple Silicon")
#endif

@main
struct Entry {
    static let usage = """
    geminirider --version
    geminirider mcp
    geminirider status [task_id]
    geminirider pool_status|list_models
    geminirider default-model [name|--clear]
    geminirider dispatch|followup [JSON arguments]
    geminirider doctor
    geminirider setup --host antigravity|claude|codex|cursor|opencode|pi|dsh|all
    geminirider prepare-pool <project>
    """

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--version"] {
            print(MCP.version)
            return
        }
        if args.isEmpty || args == ["--help"] {
            print(usage)
            return
        }
        signal(SIGPIPE, SIG_IGN)
        do {
            if args[0] == "default-model", args.count <= 2 {
                if args.count == 2 { try HybridRouter.setDefaultModel(args[1]) }
                print(HybridRouter.defaultModel ?? "")
                return
            }
            if args == ["doctor"] {
                let (data, code) = try await HybridRouter.doctor()
                let file = code == 0 ? FileHandle.standardOutput : .standardError
                try file.write(contentsOf: data + [10])
                exit(code)
            }
            if args.count == 3, args[0] == "setup", args[1] == "--host" {
                try HybridRouter.setup(host: args[2])
                print("{\"installed\":true}")
                return
            }
            let router = try HybridRouter()
            if args == ["mcp"] {
                do { try await runServer(router) }
                catch { await router.shutdown(); throw error }
                await router.shutdown()
                return
            }
            if args[0] == "prepare-pool", args.count == 2 {
                print(try await router.prepare(project: URL(fileURLWithPath: args[1])))
                return
            }
            guard let tool = Tool(rawValue: "gemini_" + args[0]), args.count <= 2
            else { fail("invalid_command", 64) }
            var arguments: [String: Any] = [:]
            if args.count == 2 {
                if tool == .status {
                    arguments["task_id"] = args[1]
                } else {
                    guard let object = try? JSONSerialization.jsonObject(with: Data(args[1].utf8)) as? [String: Any]
                    else { fail("invalid_arguments", 64) }
                    arguments = object
                }
            }
            guard let call = Call(tool: tool, arguments: arguments) else { fail("invalid_arguments", 64) }
            let data = try await router.call(call, wait: true)
            print(String(decoding: data, as: UTF8.self))
            if let record = try? JSONDecoder().decode(Snapshot.self, from: data), record.state != .completed {
                exit(Int32(record.exit_code ?? 1))
            }
        } catch let error as ToolFailure {
            fail(error.rawValue, 1)
        } catch {
            let reason = String(describing: error)
            let data = try? JSONEncoder().encode(["error": reason])
            FileHandle.standardError.write((data ?? Data()) + [10])
            exit(1)
        }
    }

    static func runServer(_ router: HybridRouter) async throws {
        let (lines, input) = AsyncStream<String>.makeStream()
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { input.finish() }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        DispatchQueue.global().async {
            while let line = readLine() {
                if case .terminated = input.yield(line) { break }
            }
            input.finish()
        }
        try await MCP { try await router.call($0) }.serve(lines)
    }

    static func fail(_ reason: String, _ code: Int32) -> Never {
        FileHandle.standardError.write(Data("{\"error\":\"\(reason)\"}\n".utf8))
        exit(code)
    }
}
