import Foundation
import TaskTimerCore

private final class HTTPResultBox: @unchecked Sendable {
    var data: Data?
    var response: URLResponse?
    var error: Error?
}

final class LocalAPIClient: @unchecked Sendable {
    let baseURL: URL
    let timeout: TimeInterval
    private let explicitToken: String?

    init(port: UInt16 = TaskTimerConfig.serverPort, timeout: TimeInterval = 2.0, authToken: String? = nil) {
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.timeout = timeout
        self.explicitToken = authToken
    }

    func isHealthy() -> Bool {
        (try? request(method: "GET", path: "/api/v1/health", body: Optional<Int>.none, responseType: HealthResponse.self))?.ok == true
    }

    /// Attempts to launch TaskTimer.app in the background if the local API is not reachable.
    func ensureAppRunningIfPossible() {
        if isHealthy() { return }
        guard let appPath = findAppBundlePath() else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-g", "-a", appPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()

        // Wait briefly (up to 1.5s) for the HTTP server to become ready
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            if isHealthy() { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func findAppBundlePath() -> String? {
        let fm = FileManager.default
        if let envPath = ProcessInfo.processInfo.environment["TASK_TIMER_APP_PATH"],
           fm.fileExists(atPath: envPath) {
            return envPath
        }
        let candidates = [
            "/Applications/TaskTimer.app",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications/TaskTimer.app")
        ]
        for candidate in candidates where fm.fileExists(atPath: candidate) {
            return candidate
        }
        // Check sibling dist/TaskTimer.app relative to current executable
        let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let sibling = execURL.deletingLastPathComponent().appendingPathComponent("TaskTimer.app").path
        if fm.fileExists(atPath: sibling) {
            return sibling
        }
        return nil
    }

    func request<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        body: Body?,
        responseType: Response.Type
    ) throws -> Response {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw TaskTimerError.invalidInput("Invalid path: \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = explicitToken ?? TaskTimerConfig.loadAPIToken() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = try TaskTimerJSON.makeEncoder().encode(body)
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        let box = HTTPResultBox()
        let sem = DispatchSemaphore(value: 0)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)

        session.dataTask(with: req) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            sem.signal()
        }.resume()

        let waitResult = sem.wait(timeout: .now() + timeout + 0.5)
        session.invalidateAndCancel()

        if waitResult == .timedOut {
            throw TaskTimerError.databaseError("Request timed out")
        }
        if let error = box.error {
            throw error
        }
        guard let http = box.response as? HTTPURLResponse, let data = box.data else {
            throw TaskTimerError.databaseError("Invalid HTTP response")
        }
        if !(200...299).contains(http.statusCode) {
            if let apiErr = try? TaskTimerJSON.makeDecoder().decode(APIErrorResponse.self, from: data) {
                throw TaskTimerError.invalidInput(apiErr.error)
            }
            throw TaskTimerError.invalidInput("HTTP \(http.statusCode)")
        }
        return try TaskTimerJSON.makeDecoder().decode(Response.self, from: data)
    }
}
