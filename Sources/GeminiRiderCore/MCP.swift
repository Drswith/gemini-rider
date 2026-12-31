import Foundation

public enum Tool: String, CaseIterable, Sendable {
    case dispatch = "gemini_dispatch", followup = "gemini_followup"
    case models = "gemini_list_models"
    case status = "gemini_status", pool = "gemini_pool_status"

    private var fields: (required: [String], optional: [String]) {
        switch self {
        case .dispatch: (["project", "prompt"], ["model", "timeout", "route"])
        case .followup: (["task_id", "prompt"], ["model", "timeout", "route"])
        case .status: ([], ["task_id", "wait_seconds"])
        case .pool, .models: ([], [])
        }
    }

    var schema: [String: Any] {
        var properties: [String: Any] = [:]
        for key in fields.required + fields.optional {
            var field: [String: Any] = ["type": "string"]
            switch key {
            case "timeout", "wait_seconds":
                field = ["type": "integer", "minimum": key == "timeout" ? 1 : 0]
            case "route": field["enum"] = Route.allCases.map(\.rawValue)
            case "task_id": field["format"] = "uuid"
            // Some tool generators treat JSON Schema patterns as full matches.
            // Keep path and whitespace checks in validate(_:) below.
            default:
                field["minLength"] = 1
                switch key {
                case "project": field["description"] = "Full absolute project directory path, starting with /."
                case "prompt": field["description"] = "Complete nonblank instruction for this round. Preserve the full text verbatim."
                case "model": field["description"] = "Full model name as returned by gemini_list_models."
                default: break
                }
            }
            properties[key] = field
        }
        let hint: String
        switch self {
        case .models: hint = "List Gemini.app models and restore the current selection. No message is sent."
        case .dispatch: hint = "Dispatch to Gemini. Use an absolute project path. If needed, show the folder connection guidance. Use gemini_status to wait."
        case .followup: hint = "Continue a completed task on its original conversation."
        case .pool: hint = "Show managed Gemini conversations for this account."
        case .status: hint = "Read task state, diagnostics and progress."
        }
        return ["name": rawValue, "description": hint, "inputSchema": [
            "type": "object", "required": fields.required, "properties": properties,
            "additionalProperties": false,
        ] as [String: Any]]
    }

    func validate(_ args: [String: Any]) -> Bool {
        guard fields.required.allSatisfy({ args[$0] != nil }) else { return false }
        for (key, value) in args {
            if fields.optional.contains(key) {
                if value is NSNull { continue }
            } else if !fields.required.contains(key) { return false }
            switch key {
            case "timeout", "wait_seconds":
                guard isNumber(value), let n = value as? Int, n >= (key == "timeout" ? 1 : 0)
                else { return false }
            case "route":
                guard let s = value as? String, Route(rawValue: s) != nil else { return false }
            case "task_id":
                guard let s = value as? String, s.utf8.count == 36, UUID(uuidString: s) != nil
                else { return false }
            default:
                guard let s = value as? String, !s.utf8.contains(0),
                      !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      key != "project" || s.hasPrefix("/") else { return false }
            }
        }
        return true
    }
}

private func isNumber(_ value: Any) -> Bool {
    guard let n = value as? NSNumber else { return false }
    return CFGetTypeID(n) != CFBooleanGetTypeID()
}

public struct Call: Sendable {
    public let tool: Tool
    public let taskID: UUID?
    public let project, prompt, model: String?
    public let timeout, waitSeconds: Int
    public let route: Route

    public init?(tool: Tool, arguments args: [String: Any]) {
        guard tool.validate(args) else { return nil }
        self.tool = tool
        taskID = (args["task_id"] as? String).flatMap(UUID.init(uuidString:))
        project = args["project"] as? String
        prompt = args["prompt"] as? String
        model = args["model"] as? String
        timeout = args["timeout"] as? Int ?? 600
        waitSeconds = args["wait_seconds"] as? Int ?? 0
        route = (args["route"] as? String).flatMap(Route.init(rawValue:)) ?? .appOnly
    }
}

public enum ToolFailure: String, Error {
    case modelsUnavailable = "models_unavailable", restoreFailed = "model_restore_failed"
    case permissionDenied = "accessibility_denied", closed = "app_closed", locked = "screen_locked_or_unknown"
    case unavailable = "backend_unavailable", missing = "task_not_found"
    case notComplete = "task_not_completed", invalidDirectory = "invalid_project", conflict = "task_conflict"
}

public actor Output {
    private let file: FileHandle
    public init(_ file: FileHandle = .standardOutput) { self.file = file }

    func send(_ data: Data) throws {
        try file.write(contentsOf: data + [10])
    }
}

public struct MCP: Sendable {
    public static let version = "0.1.3"
    public typealias Handler = @Sendable (Call) async throws -> Data
    private let handle: Handler

    public init(handle: @escaping Handler) { self.handle = handle }

    public func serve(_ lines: AsyncStream<String>, output: Output = Output()) async throws {
        try await withThrowingDiscardingTaskGroup { group in
            for await line in lines {
                group.addTask {
                    if let data = try await reply(line) { try await output.send(data) }
                }
            }
            group.cancelAll()
        }
    }

    func reply(_ line: String) async throws -> Data? {
        var id: Any = NSNull()
        func error(_ code: Int, _ message: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message],
            ])
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
        else { return try error(-32700, "Parse error") }
        guard let request = json as? [String: Any], request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return try error(-32600, "Invalid Request") }
        guard let key = request["id"] else { return nil }
        guard key is String || key is NSNull || isNumber(key) else { return try error(-32600, "Invalid Request") }
        id = key
        guard let params = (request["params"] ?? [:]) as? [String: Any]
        else { return try error(-32602, "Invalid params") }
        let result: [String: Any]
        switch method {
        case "initialize":
            let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            let requested = params["protocolVersion"] as? String ?? ""
            result = ["protocolVersion": versions.contains(requested) ? requested : versions[0],
                      "capabilities": ["tools": [String: String]()],
                      "serverInfo": ["name": "geminirider", "version": MCP.version]]
        case "ping": result = [:]
        case "tools/list": result = ["tools": Tool.allCases.map(\.schema)]
        case "tools/call":
            guard let name = params["name"] as? String, let tool = Tool(rawValue: name),
                  let args = (params["arguments"] ?? [:]) as? [String: Any],
                  let call = Call(tool: tool, arguments: args)
            else { return try error(-32602, "Invalid params") }
            let text: String
            let failed: Bool
            do {
                text = String(decoding: try await handle(call), as: UTF8.self)
                failed = false
            } catch is CancellationError { return nil }
            catch {
                let reason = (error as? ToolFailure)?.rawValue ?? "state_error"
                text = #"{"error":"\#(reason)"}"#
                failed = true
            }
            result = ["content": [["type": "text", "text": text]], "isError": failed]
        default: return try error(-32601, "Method not found")
        }
        return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
    }
}
