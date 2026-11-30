import Foundation
import Network
import TaskTimerCore

public final class LocalHTTPServer: @unchecked Sendable {
    private let engine: TimerEngine
    private let syncManager: SyncManager?
    private let requestedPort: UInt16
    public let apiToken: String
    private let queue = DispatchQueue(label: "com.tasktimer.httpserver", qos: .userInitiated)
    private let lock = NSLock()

    private var listener: NWListener?
    private var boundPort: UInt16 = 0

    public var actualPort: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return boundPort
    }

    public init(
        engine: TimerEngine,
        syncManager: SyncManager? = nil,
        port: UInt16 = TaskTimerConfig.serverPort,
        authToken: String? = nil
    ) {
        self.engine = engine
        self.syncManager = syncManager
        self.requestedPort = port
        self.apiToken = authToken ?? TaskTimerConfig.loadOrCreateAPIToken()
    }

    public func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let nwPort = NWEndpoint.Port(rawValue: requestedPort) {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        } else {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        }

        let listener = try NWListener(using: params)
        let readySemaphore = DispatchSemaphore(value: 0)
        final class StartupBox: @unchecked Sendable {
            var error: Error?
            var signalled = false
        }
        let startup = StartupBox()

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let port = listener.port?.rawValue {
                    self?.lock.lock()
                    self?.boundPort = port
                    self?.lock.unlock()
                }
                if !startup.signalled {
                    startup.signalled = true
                    readySemaphore.signal()
                }
            case .failed(let err):
                startup.error = err
                if !startup.signalled {
                    startup.signalled = true
                    readySemaphore.signal()
                }
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        self.listener = listener
        listener.start(queue: queue)

        _ = readySemaphore.wait(timeout: .now() + 3.0)
        if let err = startup.error {
            listener.cancel()
            self.listener = nil
            throw err
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        lock.lock()
        boundPort = 0
        lock.unlock()
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            if let parsed = Self.tryParseHTTPRequest(accumulated) {
                let responseData = self.routeAndEncode(request: parsed)
                connection.send(content: responseData, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }

            if isComplete || accumulated.count > 1_048_576 {
                let badResp = Self.makeHTTPResponse(statusCode: 400, reason: "Bad Request", body: Data("{\"error\":\"Malformed HTTP request\"}".utf8))
                connection.send(content: badResp, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }

            self.receiveRequest(on: connection, buffer: accumulated)
        }
    }

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let queryItems: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private static func tryParseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else {
            return nil
        }
        let headerData = data[..<headerRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return nil
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        let components = URLComponents(string: "http://localhost" + rawTarget)
        let path = components?.path ?? rawTarget
        var queryMap: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            if let val = item.value {
                queryMap[item.name] = val
            }
        }

        var contentLength = 0
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
                if key == "content-length" {
                    contentLength = Int(val) ?? 0
                }
            }
        }

        let bodyStart = headerRange.upperBound
        let availableBody = data.count - bodyStart
        guard availableBody >= contentLength else {
            return nil
        }

        let body = contentLength > 0 ? Data(data[bodyStart..<(bodyStart + contentLength)]) : Data()
        return ParsedHTTPRequest(method: method, path: path, queryItems: queryMap, headers: headers, body: body)
    }

    private func isAllowedHost(_ rawHost: String?) -> Bool {
        guard let rawHost = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let port = actualPort > 0 ? actualPort : requestedPort
        var allowed: Set<String> = ["127.0.0.1", "localhost", "[::1]"]
        if port > 0 {
            allowed.insert("127.0.0.1:\(port)")
            allowed.insert("localhost:\(port)")
            allowed.insert("[::1]:\(port)")
        }
        return allowed.contains(rawHost)
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private func routeAndEncode(request: ParsedHTTPRequest) -> Data {
        // 1. DNS Rebinding defense: strictly validate Host header
        guard isAllowedHost(request.headers["host"]) else {
            return jsonResponse(403, APIErrorResponse(error: "Forbidden host"))
        }

        // 2. CSRF defense: reject browser-originated requests carrying Origin header
        if let origin = request.headers["origin"], !origin.isEmpty {
            return jsonResponse(403, APIErrorResponse(error: "Cross-origin requests are forbidden"))
        }

        // 3. Bearer token authentication for all endpoints except minimal health check
        if !(request.method == "GET" && request.path == "/api/v1/health") {
            guard let authHeader = request.headers["authorization"],
                  authHeader.hasPrefix("Bearer ") else {
                return jsonResponse(401, APIErrorResponse(error: "Unauthorized"))
            }
            let supplied = String(authHeader.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespaces)
            guard Self.constantTimeEquals(supplied, apiToken) else {
                return jsonResponse(401, APIErrorResponse(error: "Unauthorized"))
            }
        }

        // 4. Require application/json Content-Type on state-changing requests with a body
        if (request.method == "POST" || request.method == "PATCH" || request.method == "PUT") && !request.body.isEmpty {
            let ct = (request.headers["content-type"] ?? "").lowercased()
            guard ct.hasPrefix("application/json") else {
                return jsonResponse(415, APIErrorResponse(error: "Content-Type must be application/json"))
            }
        }

        do {
            switch (request.method, request.path) {
            case ("GET", "/api/v1/health"):
                return jsonResponse(200, HealthResponse())

            case ("GET", "/api/v1/status"):
                return jsonResponse(200, try engine.statusSnapshot())

            case ("GET", "/api/v1/settings"):
                return jsonResponse(200, engine.currentSettings())

            case ("PATCH", "/api/v1/settings"):
                let req = try decodeBody(AutoControlSettings.self, from: request.body)
                return jsonResponse(200, try engine.updateSettings(req))

            case ("GET", "/api/v1/sync/status"):
                guard let syncManager else {
                    return jsonResponse(501, APIErrorResponse(error: "Sync manager not configured"))
                }
                return jsonResponse(200, syncManager.statusSnapshot())

            case ("PATCH", "/api/v1/sync/settings"):
                guard let syncManager else {
                    return jsonResponse(501, APIErrorResponse(error: "Sync manager not configured"))
                }
                let req = try decodeBody(SyncSettings.self, from: request.body)
                return jsonResponse(200, try syncManager.updateSettings(req))

            case ("POST", "/api/v1/sync/now"):
                guard let syncManager else {
                    return jsonResponse(501, APIErrorResponse(error: "Sync manager not configured"))
                }
                let req = request.body.isEmpty ? SyncNowRequest() : try decodeBody(SyncNowRequest.self, from: request.body)
                let res = try syncManager.syncNow(overrideRemoteURL: req.remoteURL)
                return jsonResponse(200, res)

            case ("GET", "/api/v1/projects"):
                return jsonResponse(200, try engine.listProjects())

            case ("POST", "/api/v1/projects"):
                let req = try decodeBody(CreateProjectRequest.self, from: request.body)
                let project = try engine.createProject(
                    name: req.name,
                    colorHex: req.colorHex,
                    workspacePaths: req.workspacePaths ?? [],
                    keywords: req.keywords ?? [],
                    associatedApps: req.associatedApps ?? []
                )
                return jsonResponse(201, project)

            case ("GET", "/api/v1/logs"):
                let projectId = request.queryItems["projectId"].flatMap(UUID.init(uuidString:))
                if request.queryItems["period"] == "all" {
                    let report = try engine.allTimeLogsReport(projectId: projectId)
                    return jsonResponse(200, report)
                }
                let today = Date()
                let fromDate = request.queryItems["from"].flatMap { LogAnalytics.parseDateKey($0) } ?? today
                let toDate = request.queryItems["to"].flatMap { LogAnalytics.parseDateKey($0) } ?? fromDate
                let daySpan = abs(Calendar.current.dateComponents([.day], from: fromDate, to: toDate).day ?? 0)
                guard daySpan <= 366 else {
                    return jsonResponse(400, APIErrorResponse(error: "Date range must not exceed 366 days"))
                }
                let report = try engine.logsReport(from: fromDate, toInclusive: toDate, projectId: projectId)
                return jsonResponse(200, report)

            case ("POST", "/api/v1/sessions"):
                let req = try decodeBody(CreateSessionRequest.self, from: request.body)
                let created = try engine.addManualSession(
                    projectId: req.projectId,
                    startedAt: req.startedAt,
                    endedAt: req.endedAt,
                    note: req.note,
                    summaryItems: req.summaryItems ?? []
                )
                return jsonResponse(201, created)

            case ("POST", "/api/v1/sessions/summary"):
                let req = try decodeBody(AppendSummaryRequest.self, from: request.body)
                let updated = try engine.appendSummaryItems(
                    projectId: req.projectId,
                    projectName: req.projectName,
                    conversationId: req.conversationId,
                    items: req.items
                )
                if let updated {
                    return jsonResponse(200, updated)
                }
                return jsonResponse(404, APIErrorResponse(error: "No matching active or recent session found"))

            case ("POST", "/api/v1/timer/start"):
                let req = try decodeBody(StartTimerRequest.self, from: request.body)
                if let pid = req.projectId {
                    let session = try engine.startProject(
                        projectId: pid,
                        source: req.source ?? .manual,
                        conversationId: nil,
                        exclusive: req.exclusive ?? false,
                        note: req.note
                    )
                    let projects = try engine.listProjects(includeArchived: true)
                    guard let project = projects.first(where: { $0.id == pid }) else {
                        throw TaskTimerError.projectNotFound(pid.uuidString)
                    }
                    let status = try engine.statusSnapshot()
                    return jsonResponse(200, StartTimerResponse(project: project, session: session, created: false, status: status))
                } else if let name = req.projectName {
                    let res = try engine.startProjectByName(
                        name: name,
                        source: req.source ?? .manual,
                        createIfMissing: req.createIfMissing ?? true,
                        workspacePath: req.workspacePath,
                        keywords: req.keywords ?? [],
                        exclusive: req.exclusive ?? false,
                        note: req.note
                    )
                    let status = try engine.statusSnapshot()
                    return jsonResponse(200, StartTimerResponse(project: res.project, session: res.session, created: res.created, status: status))
                } else {
                    throw TaskTimerError.invalidInput("Either projectId or projectName is required.")
                }

            case ("POST", "/api/v1/timer/stop"):
                let req = request.body.isEmpty ? StopTimerRequest(all: true) : try decodeBody(StopTimerRequest.self, from: request.body)
                var stoppedCount = 0
                if req.all == true || (req.projectId == nil && req.projectName == nil) {
                    stoppedCount = try engine.stopAll(reason: .manual).count
                } else if let pid = req.projectId {
                    stoppedCount = (try engine.stopProject(projectId: pid, reason: .manual)) != nil ? 1 : 0
                } else if let name = req.projectName {
                    let projects = try engine.listProjects(includeArchived: true)
                    if let target = projects.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                        stoppedCount = (try engine.stopProject(projectId: target.id, reason: .manual)) != nil ? 1 : 0
                    } else {
                        throw TaskTimerError.projectNotFound(name)
                    }
                }
                let status = try engine.statusSnapshot()
                return jsonResponse(200, StopTimerResponse(stoppedCount: stoppedCount, status: status))

            case ("POST", "/api/v1/timer/resume-offer"):
                _ = try engine.resumeFromOffer()
                return jsonResponse(200, try engine.statusSnapshot())

            case ("POST", "/api/v1/timer/dismiss-offer"):
                engine.dismissResumeOffer()
                return jsonResponse(200, try engine.statusSnapshot())

            case ("POST", "/api/v1/ai/session-start"):
                let req = try decodeBody(AISessionStartRequest.self, from: request.body)
                let outcome = try engine.handleAISessionStart(
                    conversationId: req.conversationId,
                    cwd: req.cwd,
                    workspacePaths: req.workspacePaths ?? [],
                    prompt: req.prompt
                )
                return jsonResponse(200, outcome)

            case ("POST", "/api/v1/ai/activity"):
                let req = try decodeBody(AIActivityRequest.self, from: request.body)
                let outcome = try engine.handleAIActivity(
                    conversationId: req.conversationId,
                    cwd: req.cwd,
                    workspacePaths: req.workspacePaths ?? [],
                    prompt: req.prompt,
                    toolPath: req.toolPath,
                    markTurnActive: req.markTurnActive ?? true,
                    summaryItems: req.summaryItems ?? []
                )
                return jsonResponse(200, outcome)

            case ("POST", "/api/v1/ai/resolve"):
                let req = try decodeBody(AIResolveRequest.self, from: request.body)
                let res = try engine.resolveAIConversation(
                    conversationId: req.conversationId,
                    projectName: req.projectName,
                    workspacePath: req.workspacePath,
                    keywords: req.keywords ?? [],
                    createIfMissing: req.createIfMissing ?? true,
                    exclusive: req.exclusive ?? false,
                    note: req.note,
                    summaryItems: req.summaryItems ?? []
                )
                let status = try engine.statusSnapshot()
                return jsonResponse(200, StartTimerResponse(project: res.project, session: res.session, created: res.created, status: status))

            case ("POST", "/api/v1/ai/turn-end"):
                let req = try decodeBody(AITurnEndRequest.self, from: request.body)
                engine.handleAITurnEnd(conversationId: req.conversationId)
                return jsonResponse(200, SimpleOKResponse(ok: true))

            default:
                if request.path.hasPrefix("/api/v1/projects/") {
                    let idStr = String(request.path.dropFirst("/api/v1/projects/".count))
                    guard let id = UUID(uuidString: idStr) else {
                        return jsonResponse(400, APIErrorResponse(error: "Invalid project UUID"))
                    }
                    if request.method == "PATCH" {
                        let req = try decodeBody(UpdateProjectRequest.self, from: request.body)
                        let updated = try engine.updateProject(
                            id: id,
                            name: req.name,
                            colorHex: req.colorHex,
                            workspacePaths: req.workspacePaths,
                            keywords: req.keywords,
                            associatedApps: req.associatedApps,
                            isArchived: req.isArchived
                        )
                        return jsonResponse(200, updated)
                    } else if request.method == "DELETE" {
                        try engine.deleteProject(id: id)
                        return jsonResponse(200, SimpleOKResponse(ok: true))
                    }
                } else if request.path.hasPrefix("/api/v1/sessions/") {
                    let idStr = String(request.path.dropFirst("/api/v1/sessions/".count))
                    guard let id = UUID(uuidString: idStr) else {
                        return jsonResponse(400, APIErrorResponse(error: "Invalid session UUID"))
                    }
                    if request.method == "PATCH" {
                        let req = try decodeBody(UpdateSessionRequest.self, from: request.body)
                        let updated = try engine.updateSession(
                            sessionId: id,
                            projectId: req.projectId,
                            startedAt: req.startedAt,
                            endedAt: req.endedAt,
                            note: req.note,
                            summaryItems: req.summaryItems
                        )
                        return jsonResponse(200, updated)
                    } else if request.method == "DELETE" {
                        try engine.deleteSession(sessionId: id)
                        return jsonResponse(200, SimpleOKResponse(ok: true))
                    }
                }
                return jsonResponse(404, APIErrorResponse(error: "Not Found: \(request.method) \(request.path)"))
            }
        } catch let error as TaskTimerError {
            switch error {
            case .projectNotFound, .sessionNotFound:
                return jsonResponse(404, APIErrorResponse(error: error.localizedDescription))
            case .duplicateProjectName:
                return jsonResponse(409, APIErrorResponse(error: error.localizedDescription))
            case .invalidInput:
                return jsonResponse(400, APIErrorResponse(error: error.localizedDescription))
            case .databaseError, .syncError:
                return jsonResponse(500, APIErrorResponse(error: error.localizedDescription))
            }
        } catch {
            return jsonResponse(400, APIErrorResponse(error: error.localizedDescription))
        }
    }

    private func decodeBody<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = TaskTimerJSON.makeDecoder()
        return try decoder.decode(T.self, from: data)
    }

    private func jsonResponse<T: Encodable>(_ statusCode: Int, _ payload: T) -> Data {
        let encoder = TaskTimerJSON.makeEncoder()
        let body = (try? encoder.encode(payload)) ?? Data("{}".utf8)
        let reason: String
        switch statusCode {
        case 200: reason = "OK"
        case 201: reason = "Created"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 409: reason = "Conflict"
        case 415: reason = "Unsupported Media Type"
        case 501: reason = "Not Implemented"
        default: reason = "Internal Server Error"
        }
        return Self.makeHTTPResponse(statusCode: statusCode, reason: reason, body: body)
    }

    private static func makeHTTPResponse(statusCode: Int, reason: String, body: Data) -> Data {
        let header = "HTTP/1.1 \(statusCode) \(reason)\r\n" +
            "Content-Type: application/json; charset=utf-8\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Connection: close\r\n\r\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }
}
