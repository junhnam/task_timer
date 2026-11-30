import Foundation
import TaskTimerCore

struct TaskTimerCLIMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            exit(0)
        }

        switch command {
        case "status":
            runStatus(args: Array(args.dropFirst()))
        case "projects":
            runProjects()
        case "logs":
            runLogs(args: Array(args.dropFirst()))
        case "summarize":
            runSummarize(args: Array(args.dropFirst()))
        case "sync":
            runSync(args: Array(args.dropFirst()))
        case "start":
            runStart(args: Array(args.dropFirst()))
        case "stop":
            runStop(args: Array(args.dropFirst()))
        case "resume":
            runResumeOffer()
        case "hook":
            runHook(args: Array(args.dropFirst()))
        case "mcp":
            let client = LocalAPIClient(timeout: 3.0)
            MCPStdioServer(client: client).run()
        case "-h", "--help", "help":
            printUsage()
        default:
            fputs("Unknown command: \(command)\n", stderr)
            printUsage()
            exit(1)
        }
    }

    private static func printUsage() {
        print("""
        task-timer — Local macOS task timer CLI & AI integration helper

        Usage:
          task-timer status [--json]
          task-timer projects
          task-timer logs [--today | --days <n> | --date YYYY-MM-DD | --all] [--json]
          task-timer summarize <project-name> <bullet1> [bullet2...]
          task-timer sync [--repo <owner/repo-or-url>] [--status]
          task-timer start <project-name> [--exclusive] [--path <dir>] [--keyword <word>]
          task-timer stop [<project-name> | --all]
          task-timer resume
          task-timer hook <session-start|pre-invocation|tool-use|stop>
          task-timer mcp
        """)
    }

    private static func runStatus(args: [String]) {
        let client = LocalAPIClient()
        do {
            let status = try client.request(method: "GET", path: "/api/v1/status", body: Optional<Int>.none, responseType: TimerStatusSnapshot.self)
            if args.contains("--json") {
                let data = try TaskTimerJSON.makeEncoder().encode(status)
                print(String(data: data, encoding: .utf8) ?? "{}")
                return
            }
            print("Grand Total: \(status.formattedGrandTotal) (\(status.grandTotalSeconds)s)")
            print("Active (\(status.activeSessions.count)):")
            if status.activeSessions.isEmpty {
                print("  (none)")
            } else {
                for s in status.activeSessions {
                    let aiFlag = s.isAIWorking ? " [AI working]" : ""
                    print("  * \(s.projectName)  \(s.formattedElapsed)  (\(s.triggerSource.rawValue))\(aiFlag)")
                }
            }
            if let offer = status.resumeOffer {
                print("Auto-stopped (ready to resume): \(offer.projectNames.joined(separator: ", "))")
            }
            print("Projects (\(status.projects.count)):")
            for p in status.projects {
                let mark = p.isRunning ? "[RUN]" : "     "
                print("  \(mark) \(p.project.name): \(p.formattedTotal)")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runProjects() {
        let client = LocalAPIClient()
        do {
            let status = try client.request(method: "GET", path: "/api/v1/status", body: Optional<Int>.none, responseType: TimerStatusSnapshot.self)
            for p in status.projects {
                print("\(p.project.name)\t\(p.formattedTotal)\t\(p.totalSeconds)s")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runLogs(args: [String]) {
        let calendar = Calendar.current
        let today = Date()
        var fromDate = today
        var toDate = today
        let isAllTime = args.contains("--all")

        var i = 0
        while i < args.count {
            if args[i] == "--days", i + 1 < args.count, let days = Int(args[i + 1]), days >= 1 {
                fromDate = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
                toDate = today
                i += 2
            } else if args[i] == "--date", i + 1 < args.count, let parsed = LogAnalytics.parseDateKey(args[i + 1]) {
                fromDate = parsed
                toDate = parsed
                i += 2
            } else {
                i += 1
            }
        }

        let fromKey = LogAnalytics.dateKey(for: fromDate)
        let toKey = LogAnalytics.dateKey(for: toDate)
        let path = isAllTime ? "/api/v1/logs?period=all" : "/api/v1/logs?from=\(fromKey)&to=\(toKey)"
        let client = LocalAPIClient()
        do {
            let report = try client.request(
                method: "GET",
                path: path,
                body: Optional<Int>.none,
                responseType: LogsReport.self
            )
            if args.contains("--json") {
                let data = try TaskTimerJSON.makeEncoder().encode(report)
                print(String(data: data, encoding: .utf8) ?? "{}")
                return
            }
            print("Logs: \(report.fromDateKey) .. \(report.toDateKey)")
            print("Total: \(report.formattedTotal) (\(report.totalSeconds)s) | Active days: \(report.activeDays)")
            print("\nBy Day:")
            for day in report.dailySummaries {
                let breakdown = day.byProject.map { "\($0.projectName)=\($0.formattedTotal)" }.joined(separator: ", ")
                let detail = breakdown.isEmpty ? "-" : breakdown
                print("  \(day.dateKey)  \(day.formattedTotal)  (\(detail))")
            }
            if !report.taskSummaries.isEmpty {
                print("\nTask Summary:")
                for group in report.taskSummaries {
                    print("  [\(group.projectName)]")
                    for item in group.items {
                        print("    - \(item)")
                    }
                }
            }
            if !report.sessions.isEmpty {
                let tf = DateFormatter()
                tf.dateFormat = "MM-dd HH:mm:ss"
                print("\nSessions (\(report.sessions.count)):")
                for entry in report.sessions {
                    let startStr = tf.string(from: entry.session.startedAt)
                    let endStr = entry.session.endedAt.map { tf.string(from: $0) } ?? "running"
                    let reason = entry.session.stopReason?.rawValue ?? (entry.isRunning ? "running" : "-")
                    print("  \(startStr) - \(endStr)  \(entry.formattedDuration)  [\(entry.projectName)] (\(entry.session.triggerSource.rawValue)/\(reason))")
                    for item in entry.summaryItems {
                        print("      - \(item)")
                    }
                }
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runSummarize(args: [String]) {
        guard args.count >= 2 else {
            fputs("Usage: task-timer summarize <project-name> <bullet1> [bullet2...]\n", stderr)
            exit(1)
        }
        let projectName = args[0]
        let items = Array(args.dropFirst())
        let client = LocalAPIClient()
        do {
            let req = AppendSummaryRequest(projectName: projectName, items: items)
            let updated = try client.request(method: "POST", path: "/api/v1/sessions/summary", body: req, responseType: TimeSession.self)
            print("Updated summary (\(updated.effectiveSummaryItems.count) items):")
            for item in updated.effectiveSummaryItems {
                print("  - \(item)")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runSync(args: [String]) {
        let client = LocalAPIClient(timeout: 30.0)
        client.ensureAppRunningIfPossible()
        do {
            if args.contains("--status") {
                let st = try client.request(method: "GET", path: "/api/v1/sync/status", body: Optional<Int>.none, responseType: SyncStatusSnapshot.self)
                print("Sync enabled: \(st.settings.enabled)")
                print("Remote: \(st.settings.remoteURL.isEmpty ? "(not set)" : st.settings.remoteURL)")
                print("Auto-sync on stop: \(st.settings.autoSyncOnStop) | Interval: \(st.settings.autoSyncIntervalMinutes)m")
                print("Local DB size: \(st.localDatabaseBytes) bytes")
                if let res = st.lastResult {
                    print("Last sync: \(res.syncedAt) — \(res.message)")
                }
                if let err = st.lastError {
                    print("Last error: \(err)")
                }
                return
            }

            var repoOverride: String?
            var i = 0
            while i < args.count {
                if args[i] == "--repo", i + 1 < args.count {
                    repoOverride = args[i + 1]
                    i += 2
                } else {
                    i += 1
                }
            }

            if let repoOverride {
                let current = try client.request(method: "GET", path: "/api/v1/sync/status", body: Optional<Int>.none, responseType: SyncStatusSnapshot.self)
                var nextSettings = current.settings
                nextSettings.enabled = true
                nextSettings.remoteURL = repoOverride
                _ = try client.request(method: "PATCH", path: "/api/v1/sync/settings", body: nextSettings, responseType: SyncSettings.self)
            }

            let res = try client.request(
                method: "POST",
                path: "/api/v1/sync/now",
                body: SyncNowRequest(remoteURL: repoOverride),
                responseType: SyncResult.self
            )
            print(res.message)
        } catch {
            fputs("Sync error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runStart(args: [String]) {
        guard let name = args.first(where: { !$0.hasPrefix("--") }) else {
            fputs("Usage: task-timer start <project-name> [--exclusive] [--path <dir>] [--keyword <word>]\n", stderr)
            exit(1)
        }
        let exclusive = args.contains("--exclusive")
        var path: String?
        var keywords: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "--path", i + 1 < args.count {
                path = args[i + 1]
                i += 2
            } else if args[i] == "--keyword", i + 1 < args.count {
                keywords.append(args[i + 1])
                i += 2
            } else {
                i += 1
            }
        }

        let client = LocalAPIClient()
        client.ensureAppRunningIfPossible()
        do {
            let req = StartTimerRequest(
                projectName: name,
                createIfMissing: true,
                workspacePath: path,
                keywords: keywords,
                exclusive: exclusive,
                source: .manual
            )
            let res = try client.request(method: "POST", path: "/api/v1/timer/start", body: req, responseType: StartTimerResponse.self)
            print("Started '\(res.project.name)' (active: \(res.status.activeSessions.count), total: \(res.status.formattedGrandTotal))")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runStop(args: [String]) {
        let client = LocalAPIClient()
        let stopAll = args.isEmpty || args.contains("--all")
        let name = args.first(where: { !$0.hasPrefix("--") })
        do {
            let req = StopTimerRequest(projectName: stopAll ? nil : name, all: stopAll)
            let res = try client.request(method: "POST", path: "/api/v1/timer/stop", body: req, responseType: StopTimerResponse.self)
            print("Stopped \(res.stoppedCount) timer(s).")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runResumeOffer() {
        let client = LocalAPIClient()
        do {
            let status = try client.request(method: "POST", path: "/api/v1/timer/resume-offer", body: SimpleOKResponse(), responseType: TimerStatusSnapshot.self)
            print("Resumed. Active sessions: \(status.activeSessions.count)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    // MARK: - AI Hook Handler (Always exits 0; never blocks AI execution)

    private static func runHook(args: [String]) {
        let eventArg = args.first ?? ""
        let rawInput = FileHandle.standardInput.readDataToEndOfFile()
        let payload = (try? JSONSerialization.jsonObject(with: rawInput) as? [String: Any]) ?? [:]
        let hookEventName = payload["hookEventName"] as? String ?? ""
        let isPreToolUse = (hookEventName == "PreToolUse")

        defer {
            if isPreToolUse {
                print("{\"decision\":\"allow\"}")
            }
        }

        let rawConversationId = (payload["conversationId"] as? String)
            ?? (payload["session_id"] as? String)
            ?? "default-ai-session"
        let cwd = payload["cwd"] as? String
        let workspacePaths = payload["workspacePaths"] as? [String] ?? []
        let lastUserInput = (payload["lastUserInput"] as? String)
            ?? (payload["prompt"] as? String)

        // Detect subagent conversations and resolve their parent conversation ID.
        // Subagents must NEVER create separate projects from files they inspect;
        // instead, they only heartbeat the parent conversation's project.
        let parentConvId = parentConversationId(forSubagent: rawConversationId)
        let isSubagent = (parentConvId != nil)
        let effectiveConversationId = parentConvId ?? rawConversationId

        if isSubagent && (eventArg == "session-start" || eventArg == "stop") {
            return
        }

        let client = LocalAPIClient(timeout: 1.5)

        switch eventArg {
        case "session-start":
            client.ensureAppRunningIfPossible()
            guard client.isHealthy() else { return }
            let req = AISessionStartRequest(
                conversationId: effectiveConversationId,
                cwd: cwd,
                workspacePaths: workspacePaths,
                prompt: lastUserInput
            )
            guard let outcome = try? client.request(
                method: "POST",
                path: "/api/v1/ai/session-start",
                body: req,
                responseType: AITriggerOutcome.self
            ) else { return }

            if !outcome.started {
                // Inject lightweight context so AI can resolve existing vs new project from user intent
                let names = outcome.availableProjects.map(\.name)
                let listStr = names.isEmpty ? "(まだ登録なし)" : names.joined(separator: ", ")
                let msg = """
                [TaskTimer 連携] ローカル作業タイマーが有効です（conversationId: \(effectiveConversationId)）。
                現在登録されているプロジェクト: \(listStr)
                ユーザーから具体的な作業指示を受けたら、文脈と意図から既存プロジェクトに積み上げるか新規プロジェクトを立ち上げるかを判断し、task-timer MCP の `start_project_timer`（conversation_id に `\(effectiveConversationId)` を指定）で計測対象を確定してください。
                """
                let inject: [String: Any] = [
                    "injectSteps": [
                        ["systemMessage": ["systemMessage": msg]]
                    ]
                ]
                if let out = try? JSONSerialization.data(withJSONObject: inject),
                   let str = String(data: out, encoding: .utf8) {
                    print(str)
                }
            }

        case "pre-invocation":
            client.ensureAppRunningIfPossible()
            guard client.isHealthy() else { return }
            let req = AIActivityRequest(
                conversationId: effectiveConversationId,
                cwd: isSubagent ? nil : cwd,
                workspacePaths: isSubagent ? [] : workspacePaths,
                prompt: isSubagent ? nil : lastUserInput,
                toolPath: nil,
                markTurnActive: true
            )
            _ = try? client.request(method: "POST", path: "/api/v1/ai/activity", body: req, responseType: AITriggerOutcome.self)

        case "tool-use":
            guard client.isHealthy() else { return }
            let toolCall = payload["toolCall"] as? [String: Any]
            let toolPath = isSubagent ? nil : extractPathFromToolCall(toolCall)
            var extractedSummaries: [String] = []
            if !isSubagent,
               let cmd = extractCommandFromToolCall(toolCall),
               let summary = LogAnalytics.extractTaskSummary(fromCommand: cmd) {
                extractedSummaries.append(summary)
            }
            let req = AIActivityRequest(
                conversationId: effectiveConversationId,
                cwd: isSubagent ? nil : cwd,
                workspacePaths: isSubagent ? [] : workspacePaths,
                prompt: nil,
                toolPath: toolPath,
                markTurnActive: true,
                summaryItems: extractedSummaries
            )
            _ = try? client.request(method: "POST", path: "/api/v1/ai/activity", body: req, responseType: AITriggerOutcome.self)

        case "stop":
            guard client.isHealthy() else { return }
            let req = AITurnEndRequest(conversationId: effectiveConversationId)
            _ = try? client.request(method: "POST", path: "/api/v1/ai/turn-end", body: req, responseType: SimpleOKResponse.self)

        default:
            return
        }
    }

    private static func extractPathFromToolCall(_ toolCall: [String: Any]?) -> String? {
        guard let args = toolCall?["args"] as? [String: Any] else { return nil }
        for key in ["Path", "path", "TargetFile", "AbsolutePath", "Cwd", "cwd", "DirectoryPath"] {
            if let val = args[key] as? String, !val.isEmpty {
                return val
            }
        }
        return nil
    }

    private static func extractCommandFromToolCall(_ toolCall: [String: Any]?) -> String? {
        guard let args = toolCall?["args"] as? [String: Any] else { return nil }
        for key in ["CommandLine", "command", "Command"] {
            if let val = args[key] as? String, !val.isEmpty {
                return val
            }
        }
        return nil
    }

    private static func parentConversationId(forSubagent conversationId: String) -> String? {
        let brainRoot = (NSHomeDirectory() as NSString).appendingPathComponent(".gemini/antigravity-cli/brain")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: brainRoot) else { return nil }
        for entry in entries {
            let candidate = "\(brainRoot)/\(entry)/.system_generated/subagents/\(conversationId).json"
            if fm.fileExists(atPath: candidate) {
                return entry
            }
        }
        return nil
    }
}

TaskTimerCLIMain.main()
