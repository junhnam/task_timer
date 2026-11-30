import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class SQLiteStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    public let databaseURL: URL?

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let handle { sqlite3_close(handle) }
            throw TaskTimerError.databaseError(msg)
        }
        self.db = opened
        try configureAndMigrate()
    }

    public init(inMemory: Bool) throws {
        let url = inMemory ? nil : TaskTimerConfig.defaultDatabaseURL()
        self.databaseURL = url
        let path = url?.path ?? ":memory:"
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let handle { sqlite3_close(handle) }
            throw TaskTimerError.databaseError(msg)
        }
        self.db = opened
        try configureAndMigrate()
    }

    public func databaseFileSizeBytes() -> Int64 {
        guard let url = databaseURL else { return 0 }
        let fm = FileManager.default
        var total: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
        }
        db = nil
        lock.unlock()
    }

    private func configureAndMigrate() throws {
        try withLock {
            try exec("PRAGMA journal_mode = WAL;")
            try exec("PRAGMA foreign_keys = ON;")
            try exec("PRAGMA busy_timeout = 5000;")

            try exec("""
                CREATE TABLE IF NOT EXISTS projects (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    color_hex TEXT NOT NULL,
                    workspace_paths TEXT NOT NULL DEFAULT '[]',
                    keywords TEXT NOT NULL DEFAULT '[]',
                    associated_apps TEXT NOT NULL DEFAULT '[]',
                    is_archived INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                """)

            // Non-destructive migration for Phase 1 databases lacking `associated_apps`
            if !(try tableHasColumn(table: "projects", column: "associated_apps")) {
                try exec("ALTER TABLE projects ADD COLUMN associated_apps TEXT NOT NULL DEFAULT '[]';")
            }

            try exec("""
                CREATE UNIQUE INDEX IF NOT EXISTS idx_projects_name_lower
                ON projects (LOWER(name));
                """)

            try exec("""
                CREATE TABLE IF NOT EXISTS time_sessions (
                    id TEXT PRIMARY KEY,
                    project_id TEXT NULL REFERENCES projects(id) ON DELETE CASCADE,
                    is_pending INTEGER NOT NULL DEFAULT 0,
                    started_at REAL NOT NULL,
                    ended_at REAL NULL,
                    last_heartbeat_at REAL NOT NULL,
                    duration_seconds INTEGER NOT NULL DEFAULT 0,
                    trigger_source TEXT NOT NULL,
                    stop_reason TEXT NULL,
                    ai_conversation_id TEXT NULL,
                    note TEXT NULL,
                    summary_items TEXT NOT NULL DEFAULT '[]'
                );
                """)

            if !(try tableHasColumn(table: "time_sessions", column: "summary_items")) {
                try exec("ALTER TABLE time_sessions ADD COLUMN summary_items TEXT NOT NULL DEFAULT '[]';")
            }

            try exec("CREATE INDEX IF NOT EXISTS idx_sessions_project ON time_sessions (project_id);")
            try exec("CREATE INDEX IF NOT EXISTS idx_sessions_open ON time_sessions (ended_at);")
            try exec("CREATE INDEX IF NOT EXISTS idx_sessions_conv ON time_sessions (ai_conversation_id);")
            try exec("CREATE INDEX IF NOT EXISTS idx_sessions_started ON time_sessions (started_at);")

            try exec("""
                CREATE TABLE IF NOT EXISTS app_settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """)

            try exec("""
                CREATE TABLE IF NOT EXISTS tombstones (
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    deleted_at REAL NOT NULL,
                    PRIMARY KEY (entity_type, entity_id)
                );
                """)
        }
    }

    private func tableHasColumn(table: String, column: String) throws -> Bool {
        let stmt = try prepare("PRAGMA table_info(\(table));")
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnText(stmt, 1), name == column {
                return true
            }
        }
        return false
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func exec(_ sql: String) throws {
        guard let db else { throw TaskTimerError.databaseError("Database closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw TaskTimerError.databaseError(message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw TaskTimerError.databaseError("Database closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw TaskTimerError.databaseError(String(cString: sqlite3_errmsg(db)))
        }
        return prepared
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func encodeStringArray(_ array: [String]) -> String {
        guard let data = try? encoder.encode(array),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    private func decodeStringArray(_ text: String) -> [String] {
        guard let data = text.data(using: .utf8),
              let decoded = try? decoder.decode([String].self, from: data) else {
            return []
        }
        return decoded
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    // MARK: - Settings

    public func loadSettings() throws -> AutoControlSettings? {
        try withLock {
            let stmt = try prepare("SELECT value FROM app_settings WHERE key = 'auto_control_settings' LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW,
               let text = columnText(stmt, 0),
               let data = text.data(using: .utf8) {
                return try? decoder.decode(AutoControlSettings.self, from: data)
            }
            return nil
        }
    }

    public func saveSettings(_ settings: AutoControlSettings) throws {
        try withLock {
            let data = try encoder.encode(settings)
            let text = String(data: data, encoding: .utf8) ?? "{}"
            let stmt = try prepare("""
                INSERT INTO app_settings (key, value) VALUES ('auto_control_settings', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, text, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func loadSyncSettings() throws -> SyncSettings {
        try withLock {
            let stmt = try prepare("SELECT value FROM app_settings WHERE key = 'sync_settings' LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW,
               let text = columnText(stmt, 0),
               let data = text.data(using: .utf8),
               let decoded = try? decoder.decode(SyncSettings.self, from: data) {
                return decoded
            }
            return SyncSettings()
        }
    }

    public func saveSyncSettings(_ settings: SyncSettings) throws {
        try withLock {
            let data = try encoder.encode(settings)
            let text = String(data: data, encoding: .utf8) ?? "{}"
            let stmt = try prepare("""
                INSERT INTO app_settings (key, value) VALUES ('sync_settings', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, text, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    // MARK: - Tombstones & Sync Upserts

    public func recordTombstone(entityType: String, entityId: UUID, deletedAt: Date = Date()) throws {
        try withLock {
            let stmt = try prepare("""
                INSERT INTO tombstones (entity_type, entity_id, deleted_at)
                VALUES (?, ?, ?)
                ON CONFLICT(entity_type, entity_id) DO UPDATE SET deleted_at = MAX(deleted_at, excluded.deleted_at);
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, entityType, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, entityId.uuidString, -1, sqliteTransient)
            sqlite3_bind_double(stmt, 3, deletedAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func fetchTombstones() throws -> [TombstoneRecord] {
        try withLock {
            let stmt = try prepare("SELECT entity_type, entity_id, deleted_at FROM tombstones ORDER BY deleted_at ASC;")
            defer { sqlite3_finalize(stmt) }
            var results: [TombstoneRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let type = columnText(stmt, 0),
                   let idStr = columnText(stmt, 1),
                   let id = UUID(uuidString: idStr) {
                    let deletedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                    results.append(TombstoneRecord(entityType: type, entityId: id, deletedAt: deletedAt))
                }
            }
            return results
        }
    }

    public func upsertProjectForSync(_ project: Project) throws {
        try withLock {
            if let existing = try fetchProject(id: project.id) {
                if project.updatedAt >= existing.updatedAt {
                    try updateProject(project)
                }
                return
            }
            // Handle rare case where another device created the same project name with a different UUID
            if let sameName = try fetchProject(named: project.name), sameName.id != project.id {
                if project.updatedAt > sameName.updatedAt {
                    var renamed = sameName
                    renamed.name = "\(sameName.name) (\(sameName.id.uuidString.prefix(4)))"
                    try updateProject(renamed)
                    try insertProject(project)
                } else {
                    var renamedIncoming = project
                    renamedIncoming.name = "\(project.name) (\(project.id.uuidString.prefix(4)))"
                    try insertProject(renamedIncoming)
                }
                return
            }
            try insertProject(project)
        }
    }

    public func upsertSessionForSync(_ session: TimeSession) throws {
        try withLock {
            if let existing = try fetchSession(id: session.id) {
                // Prefer closed over open, or higher heartbeat / richer summaries
                let incomingBetter = (existing.endedAt == nil && session.endedAt != nil)
                    || (session.lastHeartbeatAt > existing.lastHeartbeatAt)
                    || (session.summaryItems.count > existing.summaryItems.count)
                if incomingBetter {
                    try updateSession(session)
                }
                return
            }
            try insertSession(session)
        }
    }

    // MARK: - Projects

    public func fetchProjects(includeArchived: Bool = false) throws -> [Project] {
        try withLock {
            let sql = includeArchived
                ? "SELECT id, name, color_hex, workspace_paths, keywords, associated_apps, is_archived, created_at, updated_at FROM projects ORDER BY created_at ASC;"
                : "SELECT id, name, color_hex, workspace_paths, keywords, associated_apps, is_archived, created_at, updated_at FROM projects WHERE is_archived = 0 ORDER BY created_at ASC;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }

            var results: [Project] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let project = readProjectRow(stmt) {
                    results.append(project)
                }
            }
            return results
        }
    }

    public func fetchProject(id: UUID) throws -> Project? {
        try withLock {
            let stmt = try prepare("""
                SELECT id, name, color_hex, workspace_paths, keywords, associated_apps, is_archived, created_at, updated_at
                FROM projects WHERE id = ? LIMIT 1;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readProjectRow(stmt)
            }
            return nil
        }
    }

    public func fetchProject(named name: String) throws -> Project? {
        try withLock {
            let stmt = try prepare("""
                SELECT id, name, color_hex, workspace_paths, keywords, associated_apps, is_archived, created_at, updated_at
                FROM projects WHERE LOWER(name) = LOWER(?) LIMIT 1;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, name.trimmingCharacters(in: .whitespacesAndNewlines), -1, sqliteTransient)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readProjectRow(stmt)
            }
            return nil
        }
    }

    public func insertProject(_ project: Project) throws {
        try withLock {
            let stmt = try prepare("""
                INSERT INTO projects (id, name, color_hex, workspace_paths, keywords, associated_apps, is_archived, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, project.id.uuidString, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, project.name, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 3, project.colorHex, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 4, encodeStringArray(project.workspacePaths), -1, sqliteTransient)
            sqlite3_bind_text(stmt, 5, encodeStringArray(project.keywords), -1, sqliteTransient)
            sqlite3_bind_text(stmt, 6, encodeStringArray(project.associatedApps), -1, sqliteTransient)
            sqlite3_bind_int(stmt, 7, project.isArchived ? 1 : 0)
            sqlite3_bind_double(stmt, 8, project.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 9, project.updatedAt.timeIntervalSince1970)

            let rc = sqlite3_step(stmt)
            if rc == SQLITE_CONSTRAINT {
                throw TaskTimerError.duplicateProjectName(project.name)
            }
            guard rc == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func updateProject(_ project: Project) throws {
        try withLock {
            let stmt = try prepare("""
                UPDATE projects
                SET name = ?, color_hex = ?, workspace_paths = ?, keywords = ?, associated_apps = ?, is_archived = ?, updated_at = ?
                WHERE id = ?;
                """)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, project.name, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, project.colorHex, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 3, encodeStringArray(project.workspacePaths), -1, sqliteTransient)
            sqlite3_bind_text(stmt, 4, encodeStringArray(project.keywords), -1, sqliteTransient)
            sqlite3_bind_text(stmt, 5, encodeStringArray(project.associatedApps), -1, sqliteTransient)
            sqlite3_bind_int(stmt, 6, project.isArchived ? 1 : 0)
            sqlite3_bind_double(stmt, 7, project.updatedAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 8, project.id.uuidString, -1, sqliteTransient)

            let rc = sqlite3_step(stmt)
            if rc == SQLITE_CONSTRAINT {
                throw TaskTimerError.duplicateProjectName(project.name)
            }
            guard rc == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func deleteProject(id: UUID, recordDeletion: Bool = true) throws {
        try withLock {
            let stmt = try prepare("DELETE FROM projects WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
            if recordDeletion {
                try recordTombstone(entityType: "project", entityId: id)
            }
        }
    }

    private func readProjectRow(_ stmt: OpaquePointer) -> Project? {
        guard let idStr = columnText(stmt, 0),
              let id = UUID(uuidString: idStr),
              let name = columnText(stmt, 1),
              let colorHex = columnText(stmt, 2) else {
            return nil
        }
        let paths = decodeStringArray(columnText(stmt, 3) ?? "[]")
        let keywords = decodeStringArray(columnText(stmt, 4) ?? "[]")
        let associatedApps = decodeStringArray(columnText(stmt, 5) ?? "[]")
        let isArchived = sqlite3_column_int(stmt, 6) != 0
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
        return Project(
            id: id,
            name: name,
            colorHex: colorHex,
            workspacePaths: paths,
            keywords: keywords,
            associatedApps: associatedApps,
            isArchived: isArchived,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    // MARK: - Sessions

    public func insertSession(_ session: TimeSession) throws {
        try withLock {
            let stmt = try prepare("""
                INSERT INTO time_sessions (
                    id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                    duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, session.id.uuidString, -1, sqliteTransient)
            if let pid = session.projectId {
                sqlite3_bind_text(stmt, 2, pid.uuidString, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 2)
            }
            sqlite3_bind_int(stmt, 3, session.isPending ? 1 : 0)
            sqlite3_bind_double(stmt, 4, session.startedAt.timeIntervalSince1970)
            if let endedAt = session.endedAt {
                sqlite3_bind_double(stmt, 5, endedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 5)
            }
            sqlite3_bind_double(stmt, 6, session.lastHeartbeatAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 7, Int32(max(0, session.durationSeconds)))
            sqlite3_bind_text(stmt, 8, session.triggerSource.rawValue, -1, sqliteTransient)
            if let stopReason = session.stopReason {
                sqlite3_bind_text(stmt, 9, stopReason.rawValue, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 9)
            }
            if let convId = session.aiConversationId {
                sqlite3_bind_text(stmt, 10, convId, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 10)
            }
            if let note = session.note {
                sqlite3_bind_text(stmt, 11, note, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 11)
            }
            sqlite3_bind_text(stmt, 12, encodeStringArray(session.summaryItems), -1, sqliteTransient)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func fetchSession(id: UUID) throws -> TimeSession? {
        try withLock {
            let stmt = try prepare("""
                SELECT id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                       duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                FROM time_sessions WHERE id = ? LIMIT 1;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readSessionRow(stmt)
            }
            return nil
        }
    }

    public func updateSession(_ session: TimeSession) throws {
        try withLock {
            let stmt = try prepare("""
                UPDATE time_sessions
                SET project_id = ?, is_pending = ?, started_at = ?, ended_at = ?,
                    last_heartbeat_at = ?, duration_seconds = ?, stop_reason = ?, note = ?, summary_items = ?
                WHERE id = ?;
                """)
            defer { sqlite3_finalize(stmt) }

            if let pid = session.projectId {
                sqlite3_bind_text(stmt, 1, pid.uuidString, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_int(stmt, 2, session.isPending ? 1 : 0)
            sqlite3_bind_double(stmt, 3, session.startedAt.timeIntervalSince1970)
            if let endedAt = session.endedAt {
                sqlite3_bind_double(stmt, 4, endedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            sqlite3_bind_double(stmt, 5, session.lastHeartbeatAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 6, Int32(max(0, session.durationSeconds)))
            if let stopReason = session.stopReason {
                sqlite3_bind_text(stmt, 7, stopReason.rawValue, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 7)
            }
            if let note = session.note {
                sqlite3_bind_text(stmt, 8, note, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            sqlite3_bind_text(stmt, 9, encodeStringArray(session.summaryItems), -1, sqliteTransient)
            sqlite3_bind_text(stmt, 10, session.id.uuidString, -1, sqliteTransient)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func updateSessionSummaryItems(sessionId: UUID, items: [String]) throws {
        try withLock {
            let stmt = try prepare("UPDATE time_sessions SET summary_items = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, encodeStringArray(items), -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, sessionId.uuidString, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func deleteSession(id: UUID, recordDeletion: Bool = true) throws {
        try withLock {
            let stmt = try prepare("DELETE FROM time_sessions WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
            if recordDeletion {
                try recordTombstone(entityType: "session", entityId: id)
            }
        }
    }

    public func updateSessionHeartbeat(sessionId: UUID, lastHeartbeatAt: Date) throws {
        try withLock {
            let stmt = try prepare("UPDATE time_sessions SET last_heartbeat_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, lastHeartbeatAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, sessionId.uuidString, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func closeSession(
        sessionId: UUID,
        endedAt: Date,
        durationSeconds: Int,
        stopReason: StopReason
    ) throws {
        try withLock {
            let stmt = try prepare("""
                UPDATE time_sessions
                SET ended_at = ?, last_heartbeat_at = ?, duration_seconds = ?, stop_reason = ?
                WHERE id = ?;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, endedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, endedAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 3, Int32(max(0, durationSeconds)))
            sqlite3_bind_text(stmt, 4, stopReason.rawValue, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 5, sessionId.uuidString, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func reassignSession(sessionId: UUID, projectId: UUID, note: String? = nil) throws {
        try withLock {
            let stmt = try prepare("""
                UPDATE time_sessions
                SET project_id = ?, is_pending = 0, note = COALESCE(?, note)
                WHERE id = ?;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, projectId.uuidString, -1, sqliteTransient)
            if let note {
                sqlite3_bind_text(stmt, 2, note, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 2)
            }
            sqlite3_bind_text(stmt, 3, sessionId.uuidString, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TaskTimerError.databaseError(lastErrorMessage())
            }
        }
    }

    public func fetchLatestProjectId(forConversationId conversationId: String) throws -> UUID? {
        try withLock {
            let stmt = try prepare("""
                SELECT project_id FROM time_sessions
                WHERE ai_conversation_id = ? AND project_id IS NOT NULL
                ORDER BY started_at DESC LIMIT 1;
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, conversationId, -1, sqliteTransient)
            if sqlite3_step(stmt) == SQLITE_ROW,
               let idStr = columnText(stmt, 0) {
                return UUID(uuidString: idStr)
            }
            return nil
        }
    }

    public func fetchOpenSessions() throws -> [TimeSession] {
        try withLock {
            let stmt = try prepare("""
                SELECT id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                       duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                FROM time_sessions
                WHERE ended_at IS NULL
                ORDER BY started_at ASC;
                """)
            defer { sqlite3_finalize(stmt) }
            var results: [TimeSession] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let session = readSessionRow(stmt) {
                    results.append(session)
                }
            }
            return results
        }
    }

    public func fetchClosedDurationByProject() throws -> [UUID: Int] {
        try withLock {
            let stmt = try prepare("""
                SELECT project_id, COALESCE(SUM(duration_seconds), 0)
                FROM time_sessions
                WHERE ended_at IS NOT NULL AND project_id IS NOT NULL
                GROUP BY project_id;
                """)
            defer { sqlite3_finalize(stmt) }
            var map: [UUID: Int] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let pidStr = columnText(stmt, 0),
                   let pid = UUID(uuidString: pidStr) {
                    map[pid] = Int(sqlite3_column_int64(stmt, 1))
                }
            }
            return map
        }
    }

    /// Returns the most recent activity timestamp per project (for sorting recently used projects to the top).
    public func fetchLastActivityByProject() throws -> [UUID: Date] {
        try withLock {
            let stmt = try prepare("""
                SELECT project_id, MAX(COALESCE(ended_at, last_heartbeat_at, started_at))
                FROM time_sessions
                WHERE project_id IS NOT NULL
                GROUP BY project_id;
                """)
            defer { sqlite3_finalize(stmt) }
            var map: [UUID: Date] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let pidStr = columnText(stmt, 0),
                   let pid = UUID(uuidString: pidStr),
                   sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                    map[pid] = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
                }
            }
            return map
        }
    }

    public func fetchEarliestSessionDate(projectId: UUID? = nil) throws -> Date? {
        try withLock {
            let sql = projectId != nil
                ? "SELECT MIN(started_at) FROM time_sessions WHERE project_id = ?;"
                : "SELECT MIN(started_at) FROM time_sessions;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let projectId {
                sqlite3_bind_text(stmt, 1, projectId.uuidString, -1, sqliteTransient)
            }
            if sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            }
            return nil
        }
    }

    public func fetchSessions(projectId: UUID? = nil) throws -> [TimeSession] {
        try withLock {
            let sql: String
            if projectId != nil {
                sql = """
                    SELECT id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                           duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                    FROM time_sessions
                    WHERE project_id = ?
                    ORDER BY started_at DESC;
                    """
            } else {
                sql = """
                    SELECT id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                           duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                    FROM time_sessions
                    ORDER BY started_at DESC;
                    """
            }
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let projectId {
                sqlite3_bind_text(stmt, 1, projectId.uuidString, -1, sqliteTransient)
            }
            var results: [TimeSession] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let session = readSessionRow(stmt) {
                    results.append(session)
                }
            }
            return results
        }
    }

    /// Fetch sessions overlapping the half-open interval [from, to).
    public func fetchSessionsOverlapping(from: Date, to: Date, projectId: UUID? = nil) throws -> [TimeSession] {
        try withLock {
            let sql: String
            if projectId != nil {
                sql = """
                    SELECT id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                           duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                    FROM time_sessions
                    WHERE project_id = ?
                      AND started_at < ?
                      AND (ended_at IS NULL OR ended_at > ?)
                    ORDER BY started_at DESC;
                    """
            } else {
                sql = """
                    SELECT id, project_id, is_pending, started_at, ended_at, last_heartbeat_at,
                           duration_seconds, trigger_source, stop_reason, ai_conversation_id, note, summary_items
                    FROM time_sessions
                    WHERE started_at < ?
                      AND (ended_at IS NULL OR ended_at > ?)
                    ORDER BY started_at DESC;
                    """
            }
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            if let projectId {
                sqlite3_bind_text(stmt, idx, projectId.uuidString, -1, sqliteTransient)
                idx += 1
            }
            sqlite3_bind_double(stmt, idx, to.timeIntervalSince1970)
            sqlite3_bind_double(stmt, idx + 1, from.timeIntervalSince1970)

            var results: [TimeSession] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let session = readSessionRow(stmt) {
                    results.append(session)
                }
            }
            return results
        }
    }

    private func readSessionRow(_ stmt: OpaquePointer) -> TimeSession? {
        guard let idStr = columnText(stmt, 0),
              let id = UUID(uuidString: idStr) else {
            return nil
        }
        let projectId = columnText(stmt, 1).flatMap(UUID.init(uuidString:))
        let isPending = sqlite3_column_int(stmt, 2) != 0
        let startedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
        let endedAt: Date? = sqlite3_column_type(stmt, 4) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
        let lastHeartbeatAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
        let durationSeconds = Int(sqlite3_column_int64(stmt, 6))
        let triggerSource = TriggerSource(rawValue: columnText(stmt, 7) ?? "manual") ?? .manual
        let stopReason = columnText(stmt, 8).flatMap(StopReason.init(rawValue:))
        let aiConvId = columnText(stmt, 9)
        let note = columnText(stmt, 10)
        let summaryItems = decodeStringArray(columnText(stmt, 11) ?? "[]")

        return TimeSession(
            id: id,
            projectId: projectId,
            isPending: isPending,
            startedAt: startedAt,
            endedAt: endedAt,
            lastHeartbeatAt: lastHeartbeatAt,
            durationSeconds: durationSeconds,
            triggerSource: triggerSource,
            stopReason: stopReason,
            aiConversationId: aiConvId,
            note: note,
            summaryItems: summaryItems
        )
    }
}
