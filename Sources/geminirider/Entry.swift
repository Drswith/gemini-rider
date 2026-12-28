import Foundation
import GeminiRiderCore
import GeminiRiderRouter

#if !arch(arm64)
#error("GeminiRider requires Apple Silicon")
#endif

@main
struct Entry {
    static let usage = """
    geminirider mcp
    geminirider status [task_id]
    geminirider dispatch|followup [JSON arguments]
    geminirider doctor
    geminirider prepare-pool|setup (unavailable)
    """

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args == ["--help"] {
            print(usage)
            return
        }
        signal(SIGPIPE, SIG_IGN)
        do {
            if args == ["doctor"] {
                let (data, code) = try HybridRouter.doctor()
                let file = code == 0 ? FileHandle.standardOutput : .standardError
                try file.write(contentsOf: data + [10])
                exit(code)
            }
            let router = try HybridRouter()
            if args == ["mcp"] {
                try await runServer(router)
                return
            }
            if ["prepare-pool", "setup"].contains(args[0]) { throw ToolFailure.unavailable }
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
            print(String(decoding: try await router.call(call), as: UTF8.self))
        } catch let error as ToolFailure {
            fail(error.rawValue, 1)
        } catch { fail("io_error", 1) }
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
        try await MCP(handle: router.call).serve(lines)
    }

    static func fail(_ reason: String, _ code: Int32) -> Never {
        FileHandle.standardError.write(Data("{\"error\":\"\(reason)\"}\n".utf8))
        exit(code)
    }
}
