import Foundation
import TaskTimerCore

/// Minimal JSON-RPC 2.0 MCP server over stdio for AI context-driven project resolution and timer control.
final class MCPStdioServer {
    private let client: LocalAPIClient

    init(client: LocalAPIClient) {
        self.client = client
    }

    func run() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            handleMessage(obj)
        }
    }

    private func handleMessage(_ msg: [String: Any]) {
        guard let method = msg["method"] as? String else { return }
        let id = msg["id"]
        let params = msg["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"] as? String ?? "2024-11-05"
            let result: [String: Any] = [
                "protocolVersion": clientVersion,
                "capabilities": [
                    "tools": [:]
                ],
                "serverInfo": [
                    "name": "task-timer",
                    "version": "0.1.0"
                ]
            ]
            sendResult(id: id, result: result)

        case "notifications/initialized":
            return

        case "ping":
            sendResult(id: id, result: [:])

        case "tools/list":
            sendResult(id: id, result: ["tools": toolDefinitions()])

        case "tools/call":
            guard let name = params["name"] as? String else {
                sendError(id: id, code: -32602, message: "Missing tool name")
                return
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            handleToolCall(id: id, name: name, args: args)

        default:
            if id != nil {
                sendError(id: id, code: -32601, message: "Method not found: \(method)")
            }
        }
    }

    private func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "list_projects",
                "description": "List all registered TaskTimer projects with their total accumulated time (seconds and HH:MM:SS), running status, workspace paths, and keywords.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "get_timer_status",
                "description": "Get the current TaskTimer status including all concurrently running project sessions, total accumulated seconds across all projects, and any pending auto-stop resume offer.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "start_project_timer",
                "description": "Start or resolve a project timer based on the current task's context and user intent. Reuses an existing project if matched by name, or creates a new project when create_if_missing is true. Supports concurrent projects (exclusive=false by default).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project_name": [
                            "type": "string",
                            "description": "Target project name (match existing project name when continuing related work, or provide a clear new project name)."
                        ],
                        "conversation_id": [
                            "type": "string",
                            "description": "Optional current AI conversation ID so any pending elapsed time from session start is seamlessly assigned to this project."
                        ],
                        "workspace_path": [
                            "type": "string",
                            "description": "Optional dedicated project/repository directory path (do NOT pass generic parent directories like ~/Documents or home)."
                        ],
                        "keywords": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Optional keywords/aliases to associate with this project for future automatic context detection."
                        ],
                        "create_if_missing": [
                            "type": "boolean",
                            "description": "Whether to create the project if it does not yet exist (default: true)."
                        ],
                        "exclusive": [
                            "type": "boolean",
                            "description": "If true, stop other currently running timers before starting this one (default: false to allow concurrent projects)."
                        ],
                        "note": [
                            "type": "string",
                            "description": "Optional short summary of the task being performed."
                        ],
                        "summary_items": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Optional bullet-point task summary items (e.g. PR title, completed milestone) to record on this session."
                        ]
                    ],
                    "required": ["project_name"]
                ]
            ],
            [
                "name": "add_session_summary",
                "description": "Append concise bullet-point task summary items (such as PR titles, commit highlights, or key deliverables) to the active or most recent session of a project.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project_name": [
                            "type": "string",
                            "description": "Target project name."
                        ],
                        "conversation_id": [
                            "type": "string",
                            "description": "Optional AI conversation ID."
                        ],
                        "items": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Bullet-point summary strings to append."
                        ]
                    ],
                    "required": ["items"]
                ]
            ],
            [
                "name": "stop_project_timer",
                "description": "Stop a specific project's timer or all running timers.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project_name": [
                            "type": "string",
                            "description": "Project name to stop. Omit or set all=true to stop all running timers."
                        ],
                        "all": [
                            "type": "boolean",
                            "description": "Stop all running timers."
                        ]
                    ]
                ]
            ]
        ]
    }

    private func handleToolCall(id: Any?, name: String, args: [String: Any]) {
        client.ensureAppRunningIfPossible()
        do {
            switch name {
            case "list_projects":
                let status = try client.request(method: "GET", path: "/api/v1/status", body: Optional<Int>.none, responseType: TimerStatusSnapshot.self)
                let lines = status.projects.map { item -> String in
                    let state = item.isRunning ? "RUNNING (\(item.formattedActiveElapsed))" : "idle"
                    let paths = item.project.workspacePaths.joined(separator: ", ")
                    let kws = item.project.keywords.joined(separator: ", ")
                    return "- \(item.project.name) | total: \(item.formattedTotal) (\(item.totalSeconds)s) | \(state) | paths: [\(paths)] | keywords: [\(kws)]"
                }
                let text = lines.isEmpty
                    ? "No projects registered yet."
                    : "Grand Total: \(status.formattedGrandTotal) (\(status.grandTotalSeconds)s)\n" + lines.joined(separator: "\n")
                sendToolText(id: id, text: text, isError: false)

            case "get_timer_status":
                let status = try client.request(method: "GET", path: "/api/v1/status", body: Optional<Int>.none, responseType: TimerStatusSnapshot.self)
                let data = try TaskTimerJSON.makeEncoder().encode(status)
                let jsonText = String(data: data, encoding: .utf8) ?? "{}"
                sendToolText(id: id, text: jsonText, isError: false)

            case "start_project_timer":
                guard let projectName = args["project_name"] as? String, !projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    sendToolText(id: id, text: "Error: project_name is required.", isError: true)
                    return
                }
                let req = AIResolveRequest(
                    conversationId: args["conversation_id"] as? String,
                    projectName: projectName,
                    workspacePath: args["workspace_path"] as? String,
                    keywords: args["keywords"] as? [String],
                    createIfMissing: args["create_if_missing"] as? Bool ?? true,
                    exclusive: args["exclusive"] as? Bool ?? false,
                    note: args["note"] as? String,
                    summaryItems: args["summary_items"] as? [String]
                )
                let res = try client.request(method: "POST", path: "/api/v1/ai/resolve", body: req, responseType: StartTimerResponse.self)
                let createdMsg = res.created ? " (created new project)" : " (existing project)"
                let summary = "Timer started for '\(res.project.name)'\(createdMsg). Active projects: \(res.status.activeSessions.count). Grand total: \(res.status.formattedGrandTotal)."
                sendToolText(id: id, text: summary, isError: false)

            case "add_session_summary":
                guard let items = args["items"] as? [String], !items.isEmpty else {
                    sendToolText(id: id, text: "Error: items array is required.", isError: true)
                    return
                }
                let req = AppendSummaryRequest(
                    projectName: args["project_name"] as? String,
                    conversationId: args["conversation_id"] as? String,
                    items: items
                )
                let updated = try client.request(method: "POST", path: "/api/v1/sessions/summary", body: req, responseType: TimeSession.self)
                sendToolText(id: id, text: "Added summary items. Current bullets: " + updated.effectiveSummaryItems.joined(separator: " / "), isError: false)

            case "stop_project_timer":
                let req = StopTimerRequest(
                    projectId: nil,
                    projectName: args["project_name"] as? String,
                    all: args["all"] as? Bool
                )
                let res = try client.request(method: "POST", path: "/api/v1/timer/stop", body: req, responseType: StopTimerResponse.self)
                sendToolText(id: id, text: "Stopped \(res.stoppedCount) timer(s). Active projects remaining: \(res.status.activeSessions.count).", isError: false)

            default:
                sendToolText(id: id, text: "Unknown tool: \(name)", isError: true)
            }
        } catch {
            sendToolText(id: id, text: "TaskTimer API unavailable or returned error: \(error.localizedDescription). Make sure TaskTimer.app is running.", isError: true)
        }
    }

    private func sendToolText(id: Any?, text: String, isError: Bool) {
        let result: [String: Any] = [
            "content": [
                ["type": "text", "text": text]
            ],
            "isError": isError
        ]
        sendResult(id: id, result: result)
    }

    private func sendResult(id: Any?, result: Any) {
        guard let id else { return }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        writeJSONLine(payload)
    }

    private func sendError(id: Any?, code: Int, message: String) {
        guard let id else { return }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
        writeJSONLine(payload)
    }

    private func writeJSONLine(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              var line = String(data: data, encoding: .utf8) else {
            return
        }
        line.append("\n")
        if let outData = line.data(using: .utf8) {
            FileHandle.standardOutput.write(outData)
        }
    }
}
