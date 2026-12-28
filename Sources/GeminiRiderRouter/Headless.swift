import Foundation
import GeminiRiderCore
import GeminiRiderFS

enum Backend: String, Sendable {
    case app = "gemini_app", cli = "gemini_cli", api = "gemini_api"
}

enum Fallback: String, Error {
    case locked = "screen_locked_password_required", full = "pool_all_busy", closed = "app_closed"
}

struct Headless: Sendable {
    let executable: URL?
    let key: String?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        executable = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0)).appending(path: "gemini") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        key = environment["GEMINI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
    }

    func choose(preferred: Backend?) throws -> Backend {
        if preferred == .api && key != nil { return .api }
        if executable != nil { return .cli }
        if key != nil { return .api }
        throw ToolFailure.unavailable
    }

    func generate(backend: Backend, project: URL, prompt: String, model: String?) async throws -> String {
        if backend == .cli, let executable {
            let process = Process()
            process.executableURL = executable
            process.currentDirectoryURL = project
            process.arguments = ["-p", "Complete the task supplied on stdin. Return the result as Markdown."]
                + (model.map { ["--model", $0] } ?? [])
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            try process.run()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global().async {
                        defer { try? input.fileHandleForWriting.close() }
                        try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                    }
                    DispatchQueue.global().async {
                        let data = output.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        if process.terminationStatus == 0, !data.isEmpty {
                            continuation.resume(returning: String(decoding: data, as: UTF8.self))
                        } else { continuation.resume(throwing: POSIXError(.EIO)) }
                    }
                }
            } onCancel: {
                if process.isRunning {
                    process.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                }
            }
        }
        guard backend == .api, let key else { throw ToolFailure.unavailable }
        let name = model ?? "gemini-2.5-flash"
        guard name.wholeMatch(of: /[a-zA-Z0-9._-]+/) != nil,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")
        else { throw POSIXError(.EINVAL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["contents": [["parts": [["text": prompt]]]]])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw POSIXError(.EIO) }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> String {
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = body["candidates"] as? [[String: Any]], let first = candidates.first,
              first["finishReason"] as? String == "STOP", let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { throw POSIXError(.EIO) }
        let result = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        guard !result.isEmpty else { throw POSIXError(.EIO) }
        return result
    }
}
