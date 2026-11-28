import Foundation

/// Represents the portable JSON payload stored in the Git sync repository:
/// - `projects.json`
/// - `deleted.json`
/// - `sessions/YYYY-MM.json`
public struct RemoteSyncData: Codable, Sendable, Equatable {
    public var projects: [Project]
    public var sessionsByMonth: [String: [TimeSession]]
    public var tombstones: [TombstoneRecord]

    public init(
        projects: [Project] = [],
        sessionsByMonth: [String: [TimeSession]] = [:],
        tombstones: [TombstoneRecord] = []
    ) {
        self.projects = projects
        self.sessionsByMonth = sessionsByMonth
        self.tombstones = tombstones
    }
}

public protocol GitSyncTransport: Sendable {
    func pullRemoteData(remoteURL: String) throws -> RemoteSyncData
    func pushMergedData(_ data: RemoteSyncData, remoteURL: String, commitMessage: String) throws -> Bool
}

/// Concrete Git-based transport storing monthly JSON files in a dedicated private repository.
/// Uses standard `git` with the user's macOS Keychain / `gh` credentials (no tokens stored in the app).
public final class LocalGitRepoTransport: GitSyncTransport, @unchecked Sendable {
    private let workingDirectory: URL
    private let lock = NSLock()

    public init(workingDirectory: URL) {
        self.workingDirectory = workingDirectory
    }

    public static func defaultWorkingDirectory(for databaseURL: URL?) -> URL {
        let base = databaseURL?.deletingLastPathComponent()
            ?? TaskTimerConfig.defaultDatabaseURL().deletingLastPathComponent()
        return base.appendingPathComponent("sync-repo", isDirectory: true)
    }

    public func pullRemoteData(remoteURL: String) throws -> RemoteSyncData {
        lock.lock()
        defer { lock.unlock() }
        try prepareAndFetchLocked(remoteURL: remoteURL)
        return try readRepoFilesLocked()
    }

    public func pushMergedData(_ data: RemoteSyncData, remoteURL: String, commitMessage: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        try prepareAndFetchLocked(remoteURL: remoteURL)
        try writeRepoFilesLocked(data)

        let status = try runGit(["status", "--porcelain"])
        if status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }

        _ = try runGit(["add", "-A"])
        _ = try runGit([
            "-c", "user.name=TaskTimer Sync",
            "-c", "user.email=sync@tasktimer.local",
            "commit", "-m", commitMessage
        ])

        let branch = currentBranchLocked()
        _ = try runGit(["push", "-u", "origin", branch])
        return true
    }

    private func prepareAndFetchLocked(remoteURL: String) throws {
        let fm = FileManager.default
        let gitDir = workingDirectory.appendingPathComponent(".git")

        if !fm.fileExists(atPath: gitDir.path) {
            try fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
            _ = try runGit(["init", "-b", "main"])
            _ = try runGit(["remote", "add", "origin", remoteURL])
        } else {
            let currentOrigin = (try? runGit(["remote", "get-url", "origin"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentOrigin != remoteURL {
                if currentOrigin == nil || currentOrigin!.isEmpty {
                    _ = try runGit(["remote", "add", "origin", remoteURL])
                } else {
                    _ = try runGit(["remote", "set-url", "origin", remoteURL])
                }
            }
        }

        // Fetch remote refs; an empty brand-new repo succeeds with no remote branch yet.
        _ = try runGit(["fetch", "origin"])

        // Align working tree cleanly to remote main/master if present so merge happens deterministically in Swift
        if let remoteRef = detectRemoteDefaultRefLocked() {
            let branch = remoteRef.replacingOccurrences(of: "origin/", with: "")
            _ = try runGit(["checkout", "-B", branch, remoteRef])
        }
    }

    private func detectRemoteDefaultRefLocked() -> String? {
        for candidate in ["origin/main", "origin/master"] {
            if (try? runGit(["rev-parse", "--verify", candidate])) != nil {
                return candidate
            }
        }
        return nil
    }

    private func currentBranchLocked() -> String {
        if let out = try? runGit(["rev-parse", "--abbrev-ref", "HEAD"]) {
            let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != "HEAD" {
                return trimmed
            }
        }
        return "main"
    }

    private func readRepoFilesLocked() throws -> RemoteSyncData {
        let fm = FileManager.default
        let decoder = TaskTimerJSON.makeDecoder()

        var projects: [Project] = []
        let projectsURL = workingDirectory.appendingPathComponent("projects.json")
        if fm.fileExists(atPath: projectsURL.path), let data = try? Data(contentsOf: projectsURL) {
            projects = (try? decoder.decode([Project].self, from: data)) ?? []
        }

        var tombstones: [TombstoneRecord] = []
        let deletedURL = workingDirectory.appendingPathComponent("deleted.json")
        if fm.fileExists(atPath: deletedURL.path), let data = try? Data(contentsOf: deletedURL) {
            tombstones = (try? decoder.decode([TombstoneRecord].self, from: data)) ?? []
        }

        var sessionsByMonth: [String: [TimeSession]] = [:]
        let sessionsDir = workingDirectory.appendingPathComponent("sessions", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                let monthKey = file.deletingPathExtension().lastPathComponent
                if let data = try? Data(contentsOf: file),
                   let list = try? decoder.decode([TimeSession].self, from: data) {
                    sessionsByMonth[monthKey] = list
                }
            }
        }

        return RemoteSyncData(projects: projects, sessionsByMonth: sessionsByMonth, tombstones: tombstones)
    }

    private func writeRepoFilesLocked(_ payload: RemoteSyncData) throws {
        let fm = FileManager.default
        let encoder = TaskTimerJSON.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let projectsURL = workingDirectory.appendingPathComponent("projects.json")
        let projData = try encoder.encode(payload.projects.sorted { $0.id.uuidString < $1.id.uuidString })
        try projData.write(to: projectsURL, options: .atomic)

        let deletedURL = workingDirectory.appendingPathComponent("deleted.json")
        let delData = try encoder.encode(payload.tombstones.sorted {
            if $0.entityType != $1.entityType { return $0.entityType < $1.entityType }
            return $0.entityId.uuidString < $1.entityId.uuidString
        })
        try delData.write(to: deletedURL, options: .atomic)

        let sessionsDir = workingDirectory.appendingPathComponent("sessions", isDirectory: true)
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        // Remove month files no longer containing sessions
        let existingFiles = (try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ?? []
        let validKeys = Set(payload.sessionsByMonth.keys)
        for file in existingFiles where file.pathExtension == "json" {
            let key = file.deletingPathExtension().lastPathComponent
            if !validKeys.contains(key) {
                try? fm.removeItem(at: file)
            }
        }

        for (monthKey, sessions) in payload.sessionsByMonth {
            let sorted = sessions.sorted {
                if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            let fileURL = sessionsDir.appendingPathComponent("\(monthKey).json")
            let data = try encoder.encode(sorted)
            try data.write(to: fileURL, options: .atomic)
        }

        // Write a short README if missing so the private data repo is self-documenting
        let readmeURL = workingDirectory.appendingPathComponent("README.md")
        if !fm.fileExists(atPath: readmeURL.path) {
            let text = """
            # TaskTimer Sync Data

            Automatically managed by `task_timer`.
            - `projects.json`: Project metadata
            - `sessions/YYYY-MM.json`: Monthly archived/completed work sessions
            - `deleted.json`: Deletion tombstones for multi-device consistency
            """
            try text.write(to: readmeURL, atomically: true, encoding: .utf8)
        }
    }

    @discardableResult
    private func runGit(_ args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = workingDirectory

        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        proc.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr

        try proc.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        let outStr = String(data: outData, encoding: .utf8) ?? ""
        let errStr = String(data: errData, encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 {
            let detail = errStr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TaskTimerError.syncError("git \(args.first ?? "") failed: \(detail.isEmpty ? outStr : detail)")
        }
        return outStr
    }
}

public final class SyncManager: @unchecked Sendable {
    private let store: SQLiteStore
    private let transport: any GitSyncTransport
    private let clock: any TimerClock
    private let lock = NSRecursiveLock()

    private var isSyncing = false
    private var lastResult: SyncResult?
    private var lastError: String?

    public init(
        store: SQLiteStore,
        transport: (any GitSyncTransport)? = nil,
        clock: any TimerClock = SystemClock()
    ) {
        self.store = store
        self.transport = transport ?? LocalGitRepoTransport(
            workingDirectory: LocalGitRepoTransport.defaultWorkingDirectory(for: store.databaseURL)
        )
        self.clock = clock
    }

    public func currentSettings() -> SyncSettings {
        (try? store.loadSyncSettings()) ?? SyncSettings()
    }

    @discardableResult
    public func updateSettings(_ newSettings: SyncSettings) throws -> SyncSettings {
        let sanitized = SyncSettings(
            enabled: newSettings.enabled,
            remoteURL: newSettings.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines),
            autoSyncOnStop: newSettings.autoSyncOnStop,
            autoSyncIntervalMinutes: max(5, newSettings.autoSyncIntervalMinutes)
        )
        try store.saveSyncSettings(sanitized)
        return sanitized
    }

    public func statusSnapshot() -> SyncStatusSnapshot {
        lock.lock()
        let syncing = isSyncing
        let res = lastResult
        let err = lastError
        lock.unlock()
        return SyncStatusSnapshot(
            settings: currentSettings(),
            isSyncing: syncing,
            lastResult: res,
            lastError: err,
            localDatabaseBytes: store.databaseFileSizeBytes()
        )
    }

    /// Performs a deterministic bidirectional merge sync with the configured remote repository.
    /// Only completed (`endedAt != nil`, non-pending) sessions are synced to avoid churning live ticks.
    @discardableResult
    public func syncNow(overrideRemoteURL: String? = nil) throws -> SyncResult {
        let settings = currentSettings()
        let remoteURL: String
        if let override = overrideRemoteURL, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let temp = SyncSettings(enabled: true, remoteURL: override)
            remoteURL = temp.resolvedRemoteURL
        } else {
            remoteURL = settings.resolvedRemoteURL
        }

        guard !remoteURL.isEmpty else {
            throw TaskTimerError.invalidInput("同期先のリポジトリURLまたは owner/repo が設定されていません。")
        }

        lock.lock()
        if isSyncing {
            lock.unlock()
            throw TaskTimerError.syncError("現在ほかの同期が進行中です。")
        }
        isSyncing = true
        lock.unlock()

        defer {
            lock.lock()
            isSyncing = false
            lock.unlock()
        }

        do {
            // 1. Pull remote state
            let remote = try transport.pullRemoteData(remoteURL: remoteURL)

            // 2. Load local state
            let localProjects = try store.fetchProjects(includeArchived: true)
            let localSessions = try store.fetchSessions(projectId: nil).filter { $0.endedAt != nil && !$0.isPending }
            let localTombstones = try store.fetchTombstones()

            // 3. Merge tombstones (union, keeping latest deletedAt per entity)
            var tombstoneMap: [String: TombstoneRecord] = [:]
            for t in localTombstones + remote.tombstones {
                let k = "\(t.entityType):\(t.entityId.uuidString)"
                if let existing = tombstoneMap[k] {
                    if t.deletedAt > existing.deletedAt { tombstoneMap[k] = t }
                } else {
                    tombstoneMap[k] = t
                }
            }
            let deletedProjectIds = Set(tombstoneMap.values.filter { $0.entityType == "project" }.map(\.entityId))
            let deletedSessionIds = Set(tombstoneMap.values.filter { $0.entityType == "session" }.map(\.entityId))

            // Persist any newly pulled tombstones locally and remove locally deleted entities
            for t in remote.tombstones {
                try store.recordTombstone(entityType: t.entityType, entityId: t.entityId, deletedAt: t.deletedAt)
                if t.entityType == "project" {
                    try store.deleteProject(id: t.entityId, recordDeletion: false)
                } else if t.entityType == "session" {
                    try store.deleteSession(id: t.entityId, recordDeletion: false)
                }
            }

            // 4. Merge projects (LWW by updatedAt, excluding tombstoned projects)
            var mergedProjects: [UUID: Project] = [:]
            let localProjectIds = Set(localProjects.map(\.id))
            let remoteProjectIds = Set(remote.projects.map(\.id))

            for p in localProjects where !deletedProjectIds.contains(p.id) {
                mergedProjects[p.id] = p
            }

            var projectsPulled = 0
            for rp in remote.projects where !deletedProjectIds.contains(rp.id) {
                if let lp = mergedProjects[rp.id] {
                    if rp.updatedAt > lp.updatedAt {
                        mergedProjects[rp.id] = rp
                        try store.upsertProjectForSync(rp)
                        projectsPulled += 1
                    }
                } else {
                    mergedProjects[rp.id] = rp
                    try store.upsertProjectForSync(rp)
                    projectsPulled += 1
                }
            }

            let projectsPushed = mergedProjects.keys.filter { !remoteProjectIds.contains($0) && localProjectIds.contains($0) }.count

            // 5. Merge completed sessions (by UUID, excluding tombstoned sessions or sessions of deleted projects)
            let remoteAllSessions = remote.sessionsByMonth.values.flatMap { $0 }
            let localSessionIds = Set(localSessions.map(\.id))
            let remoteSessionIds = Set(remoteAllSessions.map(\.id))

            var mergedSessions: [UUID: TimeSession] = [:]
            for s in localSessions {
                if deletedSessionIds.contains(s.id) { continue }
                if let pid = s.projectId, deletedProjectIds.contains(pid) { continue }
                mergedSessions[s.id] = s
            }

            var sessionsPulled = 0
            for rs in remoteAllSessions {
                if deletedSessionIds.contains(rs.id) { continue }
                if let pid = rs.projectId, (deletedProjectIds.contains(pid) || mergedProjects[pid] == nil) { continue }
                if let ls = mergedSessions[rs.id] {
                    let remoteBetter = (rs.lastHeartbeatAt > ls.lastHeartbeatAt) || (rs.summaryItems.count > ls.summaryItems.count)
                    if remoteBetter {
                        mergedSessions[rs.id] = rs
                        try store.upsertSessionForSync(rs)
                        sessionsPulled += 1
                    }
                } else {
                    mergedSessions[rs.id] = rs
                    try store.upsertSessionForSync(rs)
                    sessionsPulled += 1
                }
            }

            let sessionsPushed = mergedSessions.keys.filter { !remoteSessionIds.contains($0) && localSessionIds.contains($0) }.count

            // 6. Group merged sessions by YYYY-MM (UTC/ISO calendar for portability across timezones)
            var sessionsByMonth: [String: [TimeSession]] = [:]
            var utcCal = Calendar(identifier: .gregorian)
            utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
            for session in mergedSessions.values {
                let comps = utcCal.dateComponents([.year, .month], from: session.startedAt)
                let key = String(format: "%04d-%02d", comps.year ?? 1970, comps.month ?? 1)
                sessionsByMonth[key, default: []].append(session)
            }

            let mergedPayload = RemoteSyncData(
                projects: Array(mergedProjects.values),
                sessionsByMonth: sessionsByMonth,
                tombstones: Array(tombstoneMap.values)
            )

            let now = clock.now
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let commitMsg = "sync: \(df.string(from: now)) (\(mergedProjects.count) projects, \(mergedSessions.count) sessions)"
            let pushed = try transport.pushMergedData(mergedPayload, remoteURL: remoteURL, commitMessage: commitMsg)

            let summaryMsg = pushed
                ? "同期完了（送信: プロジェクト \(projectsPushed) / セッション \(sessionsPushed), 受信: プロジェクト \(projectsPulled) / セッション \(sessionsPulled)）"
                : (projectsPulled > 0 || sessionsPulled > 0
                    ? "リモートから受信完了（プロジェクト \(projectsPulled) / セッション \(sessionsPulled)）"
                    : "最新状態です（差分なし）")

            let result = SyncResult(
                syncedAt: now,
                projectsPulled: projectsPulled,
                sessionsPulled: sessionsPulled,
                projectsPushed: projectsPushed,
                sessionsPushed: sessionsPushed,
                monthsSynced: sessionsByMonth.count,
                pushedToRemote: pushed,
                message: summaryMsg
            )

            lock.lock()
            self.lastResult = result
            self.lastError = nil
            lock.unlock()
            return result
        } catch {
            lock.lock()
            self.lastError = error.localizedDescription
            lock.unlock()
            throw error
        }
    }
}
