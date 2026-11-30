import Foundation

public protocol TimerClock: Sendable {
    var now: Date { get }
}

public struct SystemClock: TimerClock {
    public init() {}
    public var now: Date { Date() }
}

public enum TimerEngineEvent: Sendable, Equatable {
    case stateChanged
    case sessionCompleted
    case resumeReminderTriggered(ResumeOffer)
    case autoResumed(AutoResumeNotificationInfo)
}

public struct AITriggerOutcome: Codable, Sendable, Equatable {
    public let matchedProjectId: UUID?
    public let matchedProjectName: String?
    public let started: Bool
    public let isPending: Bool
    public let createdProject: Bool
    public let availableProjects: [Project]

    public init(
        matchedProjectId: UUID?,
        matchedProjectName: String?,
        started: Bool,
        isPending: Bool,
        createdProject: Bool,
        availableProjects: [Project]
    ) {
        self.matchedProjectId = matchedProjectId
        self.matchedProjectName = matchedProjectName
        self.started = started
        self.isPending = isPending
        self.createdProject = createdProject
        self.availableProjects = availableProjects
    }
}

public final class TimerEngine: @unchecked Sendable {
    private enum SessionKey: Hashable {
        case project(UUID)
        case pending(String)
    }

    private struct ActiveRuntime {
        var session: TimeSession
        var activeAIConversations: Set<String>
        var lastAIActivityAt: Date?
        var lastUserActivityAt: Date
        var lastPersistedHeartbeatAt: Date
    }

    private let store: SQLiteStore
    private let clock: any TimerClock
    private var settings: AutoControlSettings
    private let aiTurnMaxSilenceSeconds: TimeInterval
    private let checkpointIntervalSeconds: TimeInterval
    private let lock = NSRecursiveLock()

    private var activeRuntimes: [SessionKey: ActiveRuntime] = [:]
    private var conversationToProject: [String: UUID] = [:]
    private var resumeOffer: ResumeOffer?
    private var awaitingUserReturnForResumeOffer = false
    private var lastObservedOSIdleSeconds: TimeInterval = 0

    private var eventHandler: (@Sendable (TimerEngineEvent) -> Void)?

    public init(
        store: SQLiteStore,
        clock: any TimerClock = SystemClock(),
        idleTimeoutSeconds: TimeInterval? = nil,
        aiTurnMaxSilenceSeconds: TimeInterval = TaskTimerConfig.defaultAITurnMaxSilenceSeconds,
        checkpointIntervalSeconds: TimeInterval = TaskTimerConfig.checkpointIntervalSeconds,
        initialSettings: AutoControlSettings? = nil
    ) {
        self.store = store
        self.clock = clock
        self.aiTurnMaxSilenceSeconds = aiTurnMaxSilenceSeconds
        self.checkpointIntervalSeconds = checkpointIntervalSeconds

        var resolvedSettings = initialSettings ?? (try? store.loadSettings()) ?? AutoControlSettings()
        if let idleTimeoutSeconds {
            resolvedSettings.idleTimeoutSeconds = max(5, Int(idleTimeoutSeconds))
        }
        self.settings = resolvedSettings
    }

    private var idleTimeoutSeconds: TimeInterval {
        TimeInterval(max(5, settings.idleTimeoutSeconds))
    }

    public func setEventHandler(_ handler: (@Sendable (TimerEngineEvent) -> Void)?) {
        lock.lock()
        eventHandler = handler
        lock.unlock()
    }

    private func emit(_ event: TimerEngineEvent) {
        let handler: (@Sendable (TimerEngineEvent) -> Void)?
        lock.lock()
        handler = eventHandler
        lock.unlock()
        handler?(event)
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - Settings

    public func currentSettings() -> AutoControlSettings {
        withLock { settings }
    }

    @discardableResult
    public func updateSettings(_ newSettings: AutoControlSettings) throws -> AutoControlSettings {
        let sanitized = AutoControlSettings(
            idleTimeoutSeconds: max(5, newSettings.idleTimeoutSeconds),
            stopOnSleepAndLock: newSettings.stopOnSleepAndLock,
            autoResumeOnReturn: newSettings.autoResumeOnReturn,
            autoResumeMaxGapSeconds: max(60, newSettings.autoResumeMaxGapSeconds),
            autoResumeOnAppSwitch: newSettings.autoResumeOnAppSwitch
        )
        try withLock {
            try store.saveSettings(sanitized)
            self.settings = sanitized
        }
        emit(.stateChanged)
        return sanitized
    }

    // MARK: - Startup Recovery

    @discardableResult
    public func recoverUnclosedSessions() throws -> Int {
        let count: Int = try withLock {
            let openSessions = try store.fetchOpenSessions()
            for session in openSessions {
                let endAt = max(session.startedAt, session.lastHeartbeatAt)
                let duration = max(0, Int(floor(endAt.timeIntervalSince(session.startedAt))))
                try store.closeSession(
                    sessionId: session.id,
                    endedAt: endAt,
                    durationSeconds: duration,
                    stopReason: .crashRecovery
                )
            }
            return openSessions.count
        }
        if count > 0 {
            emit(.stateChanged)
        }
        return count
    }

    // MARK: - Project CRUD

    public func listProjects(includeArchived: Bool = false) throws -> [Project] {
        try withLock {
            try store.fetchProjects(includeArchived: includeArchived)
        }
    }

    @discardableResult
    public func createProject(
        name: String,
        colorHex: String? = nil,
        workspacePaths: [String] = [],
        keywords: [String] = [],
        associatedApps: [String] = []
    ) throws -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TaskTimerError.invalidInput("Project name must not be empty.")
        }

        let created: Project = try withLock {
            let existing = try store.fetchProjects(includeArchived: true)
            let chosenColor = colorHex ?? ProjectColorPalette.colorHex(forIndex: existing.count)
            let normalizedPaths = Array(Set(workspacePaths.map(ProjectMatcher.normalizePath).filter { !$0.isEmpty })).sorted()
            let normalizedKeywords = Array(Set(keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            let normalizedApps = Array(Set(associatedApps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            let now = clock.now
            let project = Project(
                name: trimmed,
                colorHex: chosenColor,
                workspacePaths: normalizedPaths,
                keywords: normalizedKeywords,
                associatedApps: normalizedApps,
                isArchived: false,
                createdAt: now,
                updatedAt: now
            )
            try store.insertProject(project)
            return project
        }
        emit(.stateChanged)
        return created
    }

    @discardableResult
    public func updateProject(
        id: UUID,
        name: String? = nil,
        colorHex: String? = nil,
        workspacePaths: [String]? = nil,
        keywords: [String]? = nil,
        associatedApps: [String]? = nil,
        isArchived: Bool? = nil
    ) throws -> Project {
        let updated: Project = try withLock {
            guard var project = try store.fetchProject(id: id) else {
                throw TaskTimerError.projectNotFound(id.uuidString)
            }
            if let name {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw TaskTimerError.invalidInput("Project name must not be empty.")
                }
                project.name = trimmed
            }
            if let colorHex {
                project.colorHex = colorHex
            }
            if let workspacePaths {
                project.workspacePaths = Array(Set(workspacePaths.map(ProjectMatcher.normalizePath).filter { !$0.isEmpty })).sorted()
            }
            if let keywords {
                project.keywords = Array(Set(keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            }
            if let associatedApps {
                project.associatedApps = Array(Set(associatedApps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            }
            if let isArchived {
                project.isArchived = isArchived
                if isArchived {
                    try stopProjectLocked(projectId: id, reason: .manual, at: clock.now)
                }
            }
            project.updatedAt = clock.now
            try store.updateProject(project)
            return project
        }
        emit(.stateChanged)
        return updated
    }

    public func deleteProject(id: UUID) throws {
        try withLock {
            try stopProjectLocked(projectId: id, reason: .manual, at: clock.now)
            conversationToProject = conversationToProject.filter { $0.value != id }
            if var offer = resumeOffer {
                let paired = zip(offer.projectIds, offer.projectNames).filter { $0.0 != id }
                if paired.isEmpty {
                    resumeOffer = nil
                    awaitingUserReturnForResumeOffer = false
                } else {
                    offer.projectIds = paired.map(\.0)
                    offer.projectNames = paired.map(\.1)
                    resumeOffer = offer
                }
            }
            try store.deleteProject(id: id)
        }
        emit(.stateChanged)
    }

    // MARK: - Phase 2: Date-based Logs & Session Management

    public func logsReport(
        from startDate: Date,
        toInclusive endDate: Date,
        projectId: UUID? = nil,
        calendar: Calendar = .current
    ) throws -> LogsReport {
        try withLock {
            let rangeStart = calendar.startOfDay(for: min(startDate, endDate))
            let lastDayStart = calendar.startOfDay(for: max(startDate, endDate))
            let rangeEndExclusive = calendar.date(byAdding: .day, value: 1, to: lastDayStart) ?? lastDayStart.addingTimeInterval(86400)

            let projects = try store.fetchProjects(includeArchived: true)
            let sessions = try store.fetchSessionsOverlapping(from: rangeStart, to: rangeEndExclusive, projectId: projectId)
            return LogAnalytics.buildReport(
                from: rangeStart,
                toInclusive: lastDayStart,
                sessions: sessions,
                projects: projects,
                now: clock.now,
                calendar: calendar
            )
        }
    }

    /// Builds an all-time report spanning from the earliest recorded session to today without omitting any project.
    public func allTimeLogsReport(
        projectId: UUID? = nil,
        calendar: Calendar = .current
    ) throws -> LogsReport {
        try withLock {
            let now = clock.now
            let earliest = try store.fetchEarliestSessionDate(projectId: projectId) ?? now
            let fromDate = min(earliest, now)
            return try logsReport(from: fromDate, toInclusive: now, projectId: projectId, calendar: calendar)
        }
    }

    @discardableResult
    public func addManualSession(
        projectId: UUID,
        startedAt: Date,
        endedAt: Date,
        note: String? = nil,
        summaryItems: [String] = []
    ) throws -> TimeSession {
        guard endedAt >= startedAt else {
            throw TaskTimerError.invalidInput("終了時刻は開始時刻以降である必要があります。")
        }
        let created: TimeSession = try withLock {
            guard try store.fetchProject(id: projectId) != nil else {
                throw TaskTimerError.projectNotFound(projectId.uuidString)
            }
            let duration = max(0, Int(floor(endedAt.timeIntervalSince(startedAt))))
            let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedItems = Self.cleanSummaryItems(summaryItems)
            let session = TimeSession(
                projectId: projectId,
                isPending: false,
                startedAt: startedAt,
                endedAt: endedAt,
                lastHeartbeatAt: endedAt,
                durationSeconds: duration,
                triggerSource: .manual,
                stopReason: .manual,
                aiConversationId: nil,
                note: (trimmedNote?.isEmpty == false) ? trimmedNote : nil,
                summaryItems: cleanedItems
            )
            try store.insertSession(session)
            return session
        }
        emit(.stateChanged)
        return created
    }

    @discardableResult
    public func updateSession(
        sessionId: UUID,
        projectId: UUID? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        note: String? = nil,
        summaryItems: [String]? = nil
    ) throws -> TimeSession {
        let updated: TimeSession = try withLock {
            guard var session = try store.fetchSession(id: sessionId) else {
                throw TaskTimerError.sessionNotFound(sessionId.uuidString)
            }
            let isRunning = (session.endedAt == nil)
            if isRunning && (startedAt != nil || endedAt != nil) {
                throw TaskTimerError.invalidInput("計測中のセッションの開始・終了時刻は停止後に編集してください。")
            }

            if let projectId {
                guard try store.fetchProject(id: projectId) != nil else {
                    throw TaskTimerError.projectNotFound(projectId.uuidString)
                }
                session.projectId = projectId
                session.isPending = false
            }

            if let startedAt {
                session.startedAt = startedAt
            }
            if let endedAt {
                session.endedAt = endedAt
                session.lastHeartbeatAt = endedAt
            }

            if let end = session.endedAt {
                guard end >= session.startedAt else {
                    throw TaskTimerError.invalidInput("終了時刻は開始時刻以降である必要があります。")
                }
                session.durationSeconds = max(0, Int(floor(end.timeIntervalSince(session.startedAt))))
            }

            if let note {
                let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                session.note = trimmed.isEmpty ? nil : trimmed
            }

            if let summaryItems {
                session.summaryItems = Self.cleanSummaryItems(summaryItems)
            }

            try store.updateSession(session)

            // Sync in-memory runtime if active
            for (key, var runtime) in activeRuntimes where runtime.session.id == sessionId {
                runtime.session.note = session.note
                runtime.session.summaryItems = session.summaryItems
                activeRuntimes[key] = runtime
            }

            return session
        }
        emit(.stateChanged)
        return updated
    }

    /// Appends bullet-point summary items to an active session (or most recent session for the project/conversation).
    @discardableResult
    public func appendSummaryItems(
        projectId: UUID? = nil,
        projectName: String? = nil,
        conversationId: String? = nil,
        items: [String]
    ) throws -> TimeSession? {
        let cleaned = Self.cleanSummaryItems(items)
        guard !cleaned.isEmpty else { return nil }

        let updated: TimeSession? = try withLock {
            var targetProjectId = projectId
            if targetProjectId == nil, let name = projectName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                targetProjectId = try store.fetchProject(named: name)?.id
            }
            if targetProjectId == nil, let conv = conversationId, !conv.isEmpty {
                if let mapped = conversationToProject[conv] {
                    targetProjectId = mapped
                } else {
                    targetProjectId = try store.fetchLatestProjectId(forConversationId: conv)
                }
            }

            // 1. Prefer an active runtime session
            if let pid = targetProjectId, var runtime = activeRuntimes[.project(pid)] {
                let merged = Self.mergeSummaryItems(existing: runtime.session.summaryItems, adding: cleaned)
                if merged != runtime.session.summaryItems {
                    runtime.session.summaryItems = merged
                    activeRuntimes[.project(pid)] = runtime
                    try store.updateSessionSummaryItems(sessionId: runtime.session.id, items: merged)
                }
                return runtime.session
            }
            if let conv = conversationId, var pending = activeRuntimes[.pending(conv)] {
                let merged = Self.mergeSummaryItems(existing: pending.session.summaryItems, adding: cleaned)
                if merged != pending.session.summaryItems {
                    pending.session.summaryItems = merged
                    activeRuntimes[.pending(conv)] = pending
                    try store.updateSessionSummaryItems(sessionId: pending.session.id, items: merged)
                }
                return pending.session
            }

            // 2. Fall back to the most recent session for that project
            if let pid = targetProjectId,
               var latest = try store.fetchSessions(projectId: pid).first {
                let merged = Self.mergeSummaryItems(existing: latest.summaryItems, adding: cleaned)
                if merged != latest.summaryItems {
                    latest.summaryItems = merged
                    try store.updateSessionSummaryItems(sessionId: latest.id, items: merged)
                }
                return latest
            }

            return nil
        }

        if updated != nil {
            emit(.stateChanged)
        }
        return updated
    }

    public func deleteSession(sessionId: UUID) throws {
        try withLock {
            guard try store.fetchSession(id: sessionId) != nil else {
                throw TaskTimerError.sessionNotFound(sessionId.uuidString)
            }
            for (key, runtime) in activeRuntimes where runtime.session.id == sessionId {
                activeRuntimes.removeValue(forKey: key)
            }
            try store.deleteSession(id: sessionId)
        }
        emit(.stateChanged)
    }

    // MARK: - Timer Controls (Concurrent + Exclusive Switch)

    @discardableResult
    public func startProject(
        projectId: UUID,
        source: TriggerSource = .manual,
        conversationId: String? = nil,
        exclusive: Bool = false,
        note: String? = nil
    ) throws -> TimeSession {
        let session: TimeSession = try withLock {
            try startProjectLocked(
                projectId: projectId,
                source: source,
                conversationId: conversationId,
                markTurnActive: false,
                exclusive: exclusive,
                note: note
            )
        }
        emit(.stateChanged)
        return session
    }

    @discardableResult
    public func startProjectByName(
        name: String,
        source: TriggerSource = .manual,
        createIfMissing: Bool = true,
        workspacePath: String? = nil,
        keywords: [String] = [],
        exclusive: Bool = false,
        note: String? = nil
    ) throws -> (project: Project, session: TimeSession, created: Bool) {
        let result: (Project, TimeSession, Bool) = try withLock {
            let (project, created) = try findOrCreateProjectLocked(
                name: name,
                workspacePath: workspacePath,
                keywords: keywords,
                createIfMissing: createIfMissing
            )
            let session = try startProjectLocked(
                projectId: project.id,
                source: source,
                conversationId: nil,
                markTurnActive: false,
                exclusive: exclusive,
                note: note
            )
            return (project, session, created)
        }
        emit(.stateChanged)
        return result
    }

    @discardableResult
    public func stopProject(projectId: UUID, reason: StopReason = .manual) throws -> TimeSession? {
        let stopped: TimeSession? = try withLock {
            try stopProjectLocked(projectId: projectId, reason: reason, at: clock.now)
        }
        if stopped != nil {
            emit(.stateChanged)
            emit(.sessionCompleted)
        }
        return stopped
    }

    @discardableResult
    public func stopAll(reason: StopReason = .manual) throws -> [TimeSession] {
        let stopped: [TimeSession] = try withLock {
            try stopAllLocked(reason: reason, at: clock.now)
        }
        if !stopped.isEmpty {
            emit(.stateChanged)
            emit(.sessionCompleted)
        }
        return stopped
    }

    /// Cancels and deletes recently auto-resumed active sessions for the given projects (used by notification "取り消す").
    public func undoAutoResume(projectIds: [UUID]) throws {
        let changed: Bool = try withLock {
            var didChange = false
            for pid in projectIds {
                let key = SessionKey.project(pid)
                if let runtime = activeRuntimes[key],
                   (runtime.session.triggerSource == .autoResume || runtime.session.triggerSource == .appSwitch) {
                    activeRuntimes.removeValue(forKey: key)
                    try store.deleteSession(id: runtime.session.id)
                    didChange = true
                }
            }
            return didChange
        }
        if changed {
            emit(.stateChanged)
        }
    }

    // MARK: - AI Integration Triggers & Context Resolution

    public func handleAISessionStart(
        conversationId: String,
        cwd: String?,
        workspacePaths: [String] = [],
        prompt: String? = nil
    ) throws -> AITriggerOutcome {
        let outcome: AITriggerOutcome = try withLock {
            let allPaths = ([cwd].compactMap { $0 }) + workspacePaths
            let projects = try store.fetchProjects(includeArchived: false)

            // 0. Restore conversation mapping from DB (survives app restarts)
            if let restoredId = try resolveKnownConversationProjectLocked(conversationId: conversationId, projects: projects) {
                let project = projects.first(where: { $0.id == restoredId })!
                _ = try startProjectLocked(
                    projectId: project.id,
                    source: .aiHook,
                    conversationId: conversationId,
                    markTurnActive: false,
                    exclusive: false,
                    note: nil
                )
                return AITriggerOutcome(
                    matchedProjectId: project.id,
                    matchedProjectName: project.name,
                    started: true,
                    isPending: false,
                    createdProject: false,
                    availableProjects: projects
                )
            }

            if let matched = ProjectMatcher.match(projects: projects, paths: allPaths, prompt: prompt) {
                conversationToProject[conversationId] = matched.project.id
                _ = try startProjectLocked(
                    projectId: matched.project.id,
                    source: .aiHook,
                    conversationId: conversationId,
                    markTurnActive: false,
                    exclusive: false,
                    note: nil
                )
                return AITriggerOutcome(
                    matchedProjectId: matched.project.id,
                    matchedProjectName: matched.project.name,
                    started: true,
                    isPending: false,
                    createdProject: false,
                    availableProjects: try store.fetchProjects(includeArchived: false)
                )
            }

            if let cwd, let inferred = ProjectMatcher.inferProjectFromGitRepository(at: cwd) {
                let (project, created) = try findOrCreateProjectLocked(
                    name: inferred.name,
                    workspacePath: inferred.rootPath,
                    keywords: [],
                    createIfMissing: true
                )
                conversationToProject[conversationId] = project.id
                _ = try startProjectLocked(
                    projectId: project.id,
                    source: .aiHook,
                    conversationId: conversationId,
                    markTurnActive: false,
                    exclusive: false,
                    note: nil
                )
                return AITriggerOutcome(
                    matchedProjectId: project.id,
                    matchedProjectName: project.name,
                    started: true,
                    isPending: false,
                    createdProject: created,
                    availableProjects: try store.fetchProjects(includeArchived: false)
                )
            }

            return AITriggerOutcome(
                matchedProjectId: nil,
                matchedProjectName: nil,
                started: false,
                isPending: false,
                createdProject: false,
                availableProjects: projects
            )
        }
        if outcome.started {
            emit(.stateChanged)
        }
        return outcome
    }

    public func handleAIActivity(
        conversationId: String,
        cwd: String? = nil,
        workspacePaths: [String] = [],
        prompt: String? = nil,
        toolPath: String? = nil,
        markTurnActive: Bool = true,
        summaryItems: [String] = []
    ) throws -> AITriggerOutcome {
        let outcome: AITriggerOutcome = try withLock {
            let now = clock.now
            let allPaths = ([toolPath, cwd].compactMap { $0 }) + workspacePaths
            let projects = try store.fetchProjects(includeArchived: false)

            var autoSummaries = Self.cleanSummaryItems(summaryItems)
            if let prompt, let extracted = LogAnalytics.extractTaskSummary(fromPrompt: prompt) {
                autoSummaries = Self.mergeSummaryItems(existing: autoSummaries, adding: [extracted])
            }

            func attachSummariesLocked(toKey key: SessionKey) throws {
                guard !autoSummaries.isEmpty, var rt = activeRuntimes[key] else { return }
                let merged = Self.mergeSummaryItems(existing: rt.session.summaryItems, adding: autoSummaries)
                if merged != rt.session.summaryItems {
                    rt.session.summaryItems = merged
                    activeRuntimes[key] = rt
                    try store.updateSessionSummaryItems(sessionId: rt.session.id, items: merged)
                }
            }

            // 1. Check in-memory or persisted DB mapping for this conversationId
            if let mappedId = try resolveKnownConversationProjectLocked(conversationId: conversationId, projects: projects),
               let project = projects.first(where: { $0.id == mappedId }) {
                _ = try startProjectLocked(
                    projectId: project.id,
                    source: .aiHook,
                    conversationId: conversationId,
                    markTurnActive: markTurnActive,
                    exclusive: false,
                    note: nil
                )
                try attachSummariesLocked(toKey: .project(project.id))
                return AITriggerOutcome(
                    matchedProjectId: project.id,
                    matchedProjectName: project.name,
                    started: true,
                    isPending: false,
                    createdProject: false,
                    availableProjects: projects
                )
            }

            // 2. Match by toolPath / cwd / workspacePaths / prompt
            if let matched = ProjectMatcher.match(projects: projects, paths: allPaths, prompt: prompt) {
                try promotePendingOrStartLocked(
                    conversationId: conversationId,
                    project: matched.project,
                    source: .aiHook,
                    markTurnActive: markTurnActive,
                    note: nil
                )
                try attachSummariesLocked(toKey: .project(matched.project.id))
                return AITriggerOutcome(
                    matchedProjectId: matched.project.id,
                    matchedProjectName: matched.project.name,
                    started: true,
                    isPending: false,
                    createdProject: false,
                    availableProjects: projects
                )
            }

            // 3. Auto-register concrete git repo when touched
            if let candidatePath = toolPath ?? cwd,
               let inferred = ProjectMatcher.inferProjectFromGitRepository(at: candidatePath) {
                let (project, created) = try findOrCreateProjectLocked(
                    name: inferred.name,
                    workspacePath: inferred.rootPath,
                    keywords: [],
                    createIfMissing: true
                )
                try promotePendingOrStartLocked(
                    conversationId: conversationId,
                    project: project,
                    source: .aiHook,
                    markTurnActive: markTurnActive,
                    note: nil
                )
                try attachSummariesLocked(toKey: .project(project.id))
                return AITriggerOutcome(
                    matchedProjectId: project.id,
                    matchedProjectName: project.name,
                    started: true,
                    isPending: false,
                    createdProject: created,
                    availableProjects: try store.fetchProjects(includeArchived: false)
                )
            }

            // 4. Start or heartbeat pending session until context resolves
            let pendingKey = SessionKey.pending(conversationId)
            if var runtime = activeRuntimes[pendingKey] {
                runtime.lastAIActivityAt = now
                if markTurnActive {
                    runtime.activeAIConversations.insert(conversationId)
                }
                activeRuntimes[pendingKey] = runtime
                try attachSummariesLocked(toKey: pendingKey)
            } else {
                clearResumeOfferLocked()
                let session = TimeSession(
                    projectId: nil,
                    isPending: true,
                    startedAt: now,
                    endedAt: nil,
                    lastHeartbeatAt: now,
                    durationSeconds: 0,
                    triggerSource: .aiHook,
                    stopReason: nil,
                    aiConversationId: conversationId,
                    note: prompt.map { String($0.prefix(120)) },
                    summaryItems: autoSummaries
                )
                try store.insertSession(session)
                activeRuntimes[pendingKey] = ActiveRuntime(
                    session: session,
                    activeAIConversations: markTurnActive ? [conversationId] : [],
                    lastAIActivityAt: now,
                    lastUserActivityAt: now,
                    lastPersistedHeartbeatAt: now
                )
            }

            return AITriggerOutcome(
                matchedProjectId: nil,
                matchedProjectName: nil,
                started: true,
                isPending: true,
                createdProject: false,
                availableProjects: projects
            )
        }
        emit(.stateChanged)
        return outcome
    }

    public func resolveAIConversation(
        conversationId: String?,
        projectName: String,
        workspacePath: String? = nil,
        keywords: [String] = [],
        createIfMissing: Bool = true,
        exclusive: Bool = false,
        note: String? = nil,
        summaryItems: [String] = []
    ) throws -> (project: Project, session: TimeSession, created: Bool) {
        let result: (Project, TimeSession, Bool) = try withLock {
            let (project, created) = try findOrCreateProjectLocked(
                name: projectName,
                workspacePath: workspacePath,
                keywords: keywords,
                createIfMissing: createIfMissing
            )

            if exclusive {
                for key in Array(activeRuntimes.keys) {
                    if case .project(let pid) = key, pid == project.id { continue }
                    if let convId = conversationId, case .pending(let pendingConv) = key, pendingConv == convId { continue }
                    try stopKeyLocked(key: key, reason: .switched, at: clock.now)
                }
            }

            let session: TimeSession
            if let conversationId, !conversationId.isEmpty {
                session = try promotePendingOrStartLocked(
                    conversationId: conversationId,
                    project: project,
                    source: .aiMcp,
                    markTurnActive: true,
                    note: note
                )
            } else {
                session = try startProjectLocked(
                    projectId: project.id,
                    source: .aiMcp,
                    conversationId: nil,
                    markTurnActive: false,
                    exclusive: false,
                    note: note
                )
            }

            let cleaned = Self.cleanSummaryItems(summaryItems)
            if !cleaned.isEmpty, var rt = activeRuntimes[.project(project.id)] {
                let merged = Self.mergeSummaryItems(existing: rt.session.summaryItems, adding: cleaned)
                if merged != rt.session.summaryItems {
                    rt.session.summaryItems = merged
                    activeRuntimes[.project(project.id)] = rt
                    try store.updateSessionSummaryItems(sessionId: rt.session.id, items: merged)
                }
            }

            return (project, session, created)
        }
        emit(.stateChanged)
        return result
    }

    public func handleAITurnEnd(conversationId: String) {
        let changed: Bool = withLock {
            let now = clock.now
            var didChange = false
            for (key, var runtime) in activeRuntimes {
                if runtime.activeAIConversations.contains(conversationId) || runtime.session.aiConversationId == conversationId {
                    runtime.activeAIConversations.remove(conversationId)
                    runtime.lastAIActivityAt = now
                    activeRuntimes[key] = runtime
                    didChange = true
                }
            }
            return didChange
        }
        if changed {
            emit(.stateChanged)
        }
    }

    // MARK: - Phase 2: Associated App Activation Auto-Resume

    /// Called when macOS activates an application in the foreground.
    /// Automatically starts/resumes any non-running project associated with that app.
    @discardableResult
    public func handleAppActivated(bundleIdentifier: String?, appName: String?) throws -> [Project] {
        var eventsToEmit: [TimerEngineEvent] = []
        let startedProjects: [Project] = try withLock {
            guard settings.autoResumeOnAppSwitch else { return [] }
            let targets = [bundleIdentifier, appName]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !targets.isEmpty else { return [] }

            let projects = try store.fetchProjects(includeArchived: false)
            var matchedToStart: [Project] = []
            for project in projects {
                guard activeRuntimes[.project(project.id)] == nil else { continue }
                let associated = project.associatedApps
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
                if associated.contains(where: { assoc in targets.contains(assoc) }) {
                    matchedToStart.append(project)
                }
            }

            guard !matchedToStart.isEmpty else { return [] }
            let now = clock.now
            for project in matchedToStart {
                _ = try startProjectLocked(
                    projectId: project.id,
                    source: .appSwitch,
                    conversationId: nil,
                    markTurnActive: false,
                    exclusive: false,
                    note: nil
                )
            }
            let info = AutoResumeNotificationInfo(
                projectIds: matchedToStart.map(\.id),
                projectNames: matchedToStart.map(\.name),
                triggerSource: .appSwitch,
                resumedAt: now
            )
            eventsToEmit.append(.stateChanged)
            eventsToEmit.append(.autoResumed(info))
            return matchedToStart
        }

        for event in eventsToEmit {
            emit(event)
        }
        return startedProjects
    }

    // MARK: - Tick, Idle Auto-Stop, Sleep, Screen Lock & Auto-Resume

    public func evaluateTick(
        osIdleSeconds: TimeInterval,
        frontmostAppName: String? = nil,
        frontmostBundleId: String? = nil
    ) throws {
        var eventsToEmit: [TimerEngineEvent] = []

        try withLock {
            let now = clock.now
            let currentIdleLimit = idleTimeoutSeconds
            let projects = try store.fetchProjects(includeArchived: false)
            let projectMap = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
            var newlyAutoStoppedManualProjects: [(UUID, String)] = []
            var newlyAutoStoppedAIProjects: [(UUID, String)] = []
            var didStateChange = false

            for (key, var runtime) in activeRuntimes {
                let associatedProject = runtime.session.projectId.flatMap { projectMap[$0] }
                let associatedAppActive = isAssociatedAppFrontmost(
                    project: associatedProject,
                    frontmostAppName: frontmostAppName,
                    frontmostBundleId: frontmostBundleId
                )

                // Strict task-scoped activity tracking:
                // - Manual/AutoResume/AppSwitch sessions track general OS input.
                // - AI-triggered sessions track ONLY that project's AI activity (or its explicitly associated app),
                //   so browsing unrelated apps does NOT prevent a finished AI task from auto-stopping after 5 minutes.
                let tracksUserInput = isUserDriven(runtime.session.triggerSource) || associatedAppActive

                if now.timeIntervalSince(runtime.lastPersistedHeartbeatAt) >= checkpointIntervalSeconds {
                    let effectiveNow = effectiveLastActivity(
                        for: runtime,
                        now: now,
                        osIdleSeconds: osIdleSeconds,
                        tracksUserInput: tracksUserInput
                    )
                    try store.updateSessionHeartbeat(sessionId: runtime.session.id, lastHeartbeatAt: effectiveNow)
                    runtime.session.lastHeartbeatAt = effectiveNow
                    runtime.lastPersistedHeartbeatAt = now
                }

                if !runtime.activeAIConversations.isEmpty {
                    let lastAI = runtime.lastAIActivityAt ?? runtime.session.startedAt
                    if now.timeIntervalSince(lastAI) >= aiTurnMaxSilenceSeconds {
                        runtime.activeAIConversations.removeAll()
                    }
                }

                if tracksUserInput && osIdleSeconds < currentIdleLimit {
                    let estimatedUserActivity = now.addingTimeInterval(-max(0, osIdleSeconds))
                    if estimatedUserActivity > runtime.lastUserActivityAt {
                        runtime.lastUserActivityAt = estimatedUserActivity
                    }
                }

                activeRuntimes[key] = runtime

                let aiRecentlyActive: Bool
                if !runtime.activeAIConversations.isEmpty {
                    aiRecentlyActive = true
                } else if let lastAI = runtime.lastAIActivityAt {
                    aiRecentlyActive = now.timeIntervalSince(lastAI) < currentIdleLimit
                } else {
                    aiRecentlyActive = false
                }

                let userRecentlyActive = tracksUserInput && (osIdleSeconds < currentIdleLimit)

                if !aiRecentlyActive && !userRecentlyActive {
                    let wasUserDriven = isUserDriven(runtime.session.triggerSource)
                    let stopAt = effectiveLastActivity(
                        for: runtime,
                        now: now,
                        osIdleSeconds: osIdleSeconds,
                        tracksUserInput: tracksUserInput
                    )
                    let closed = try stopKeyLocked(key: key, reason: .idleTimeout, at: stopAt)
                    if let pid = closed?.projectId,
                       let project = try store.fetchProject(id: pid) {
                        if wasUserDriven {
                            newlyAutoStoppedManualProjects.append((pid, project.name))
                        } else {
                            newlyAutoStoppedAIProjects.append((pid, project.name))
                        }
                    }
                    didStateChange = true
                }
            }

            // Only user-driven (manual) sessions are eligible for PC-activity auto-resume.
            // AI-triggered sessions must resume ONLY when that project's AI activity (or associated app) resumes,
            // preventing old AI projects from erroneously restarting when the user starts a different AI task.
            if !newlyAutoStoppedManualProjects.isEmpty {
                recordResumeOfferLocked(
                    projects: newlyAutoStoppedManualProjects,
                    reason: .idleTimeout,
                    stoppedAt: now,
                    allowAutoResume: true
                )
                if activeRuntimes.isEmpty && osIdleSeconds >= currentIdleLimit {
                    awaitingUserReturnForResumeOffer = true
                }
                eventsToEmit.append(.sessionCompleted)
            } else if !newlyAutoStoppedAIProjects.isEmpty {
                recordResumeOfferLocked(
                    projects: newlyAutoStoppedAIProjects,
                    reason: .idleTimeout,
                    stoppedAt: now,
                    allowAutoResume: false
                )
                // Do not auto-restart AI projects purely on mouse/keyboard movement
                awaitingUserReturnForResumeOffer = false
                eventsToEmit.append(.sessionCompleted)
            }

            // Detect user activity returning right after an auto-stop (idle, sleep, or screen lock)
            if activeRuntimes.isEmpty,
               var offer = resumeOffer,
               !offer.hasNotified,
               awaitingUserReturnForResumeOffer {
                let userReturned = (osIdleSeconds < 5.0) || (osIdleSeconds + 1.0 < lastObservedOSIdleSeconds)
                if userReturned {
                    let gap = now.timeIntervalSince(offer.stoppedAt)
                    if offer.allowAutoResume && settings.autoResumeOnReturn && gap <= TimeInterval(settings.autoResumeMaxGapSeconds) {
                        let ids = offer.projectIds
                        clearResumeOfferLocked()
                        var resumedIds: [UUID] = []
                        var resumedNames: [String] = []
                        for pid in ids {
                            if let project = try store.fetchProject(id: pid), !project.isArchived {
                                _ = try startProjectLocked(
                                    projectId: project.id,
                                    source: .autoResume,
                                    conversationId: nil,
                                    markTurnActive: false,
                                    exclusive: false,
                                    note: nil
                                )
                                resumedIds.append(project.id)
                                resumedNames.append(project.name)
                            }
                        }
                        if !resumedIds.isEmpty {
                            let info = AutoResumeNotificationInfo(
                                projectIds: resumedIds,
                                projectNames: resumedNames,
                                triggerSource: .autoResume,
                                resumedAt: now
                            )
                            eventsToEmit.append(.autoResumed(info))
                            didStateChange = true
                        }
                    } else {
                        offer.hasNotified = true
                        resumeOffer = offer
                        awaitingUserReturnForResumeOffer = false
                        eventsToEmit.append(.resumeReminderTriggered(offer))
                        didStateChange = true
                    }
                }
            }

            lastObservedOSIdleSeconds = osIdleSeconds
            if didStateChange {
                eventsToEmit.insert(.stateChanged, at: 0)
            }
        }

        for event in eventsToEmit {
            emit(event)
        }
    }

    public func handleSleep() throws {
        try handleSystemPause(reason: .sleep)
    }

    public func handleScreenLock() throws {
        try handleSystemPause(reason: .screenLock)
    }

    private func handleSystemPause(reason: StopReason) throws {
        let didStop: Bool = try withLock {
            guard settings.stopOnSleepAndLock else { return false }
            let now = clock.now
            let closed = try stopAllLocked(reason: reason, at: now)
            var manualStopped: [(UUID, String)] = []
            var aiStopped: [(UUID, String)] = []
            for session in closed {
                if let pid = session.projectId, let project = try store.fetchProject(id: pid) {
                    if isUserDriven(session.triggerSource) {
                        manualStopped.append((pid, project.name))
                    } else {
                        aiStopped.append((pid, project.name))
                    }
                }
            }
            if !manualStopped.isEmpty {
                recordResumeOfferLocked(projects: manualStopped, reason: reason, stoppedAt: now, allowAutoResume: true)
                awaitingUserReturnForResumeOffer = true
            } else if !aiStopped.isEmpty {
                recordResumeOfferLocked(projects: aiStopped, reason: reason, stoppedAt: now, allowAutoResume: false)
                awaitingUserReturnForResumeOffer = false
            }
            return !closed.isEmpty
        }
        if didStop {
            emit(.stateChanged)
        }
    }

    public func handleWake() {
        withLock {
            if let offer = resumeOffer, offer.allowAutoResume, activeRuntimes.isEmpty {
                awaitingUserReturnForResumeOffer = true
            }
        }
    }

    public func handleScreenUnlock() {
        handleWake()
    }

    @discardableResult
    public func resumeFromOffer() throws -> [TimeSession] {
        let resumed: [TimeSession] = try withLock {
            guard let offer = resumeOffer else { return [] }
            let ids = offer.projectIds
            clearResumeOfferLocked()
            var startedSessions: [TimeSession] = []
            for pid in ids {
                if let project = try store.fetchProject(id: pid), !project.isArchived {
                    let s = try startProjectLocked(
                        projectId: project.id,
                        source: .manual,
                        conversationId: nil,
                        markTurnActive: false,
                        exclusive: false,
                        note: nil
                    )
                    startedSessions.append(s)
                }
            }
            return startedSessions
        }
        if !resumed.isEmpty {
            emit(.stateChanged)
        }
        return resumed
    }

    public func dismissResumeOffer() {
        let changed: Bool = withLock {
            guard resumeOffer != nil else { return false }
            clearResumeOfferLocked()
            return true
        }
        if changed {
            emit(.stateChanged)
        }
    }

    // MARK: - Snapshot

    public func statusSnapshot() throws -> TimerStatusSnapshot {
        try withLock {
            let now = clock.now
            let projects = try store.fetchProjects(includeArchived: false)
            let closedDurations = try store.fetchClosedDurationByProject()
            let lastActivityMap = try store.fetchLastActivityByProject()
            let projectMap = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })

            var activeSnapshots: [ActiveSessionSnapshot] = []
            var activeElapsedByProject: [UUID: (elapsed: Int, isAIWorking: Bool, source: TriggerSource, lastActivity: Date)] = [:]

            for (_, runtime) in activeRuntimes {
                let elapsed = max(0, Int(floor(now.timeIntervalSince(runtime.session.startedAt))))
                let isAIWorking = !runtime.activeAIConversations.isEmpty
                let remainingIdle: Int?
                if isAIWorking {
                    remainingIdle = nil
                } else if !isUserDriven(runtime.session.triggerSource) {
                    let lastActivity = runtime.lastAIActivityAt ?? runtime.session.startedAt
                    let rem = Int(ceil(idleTimeoutSeconds - now.timeIntervalSince(lastActivity)))
                    remainingIdle = max(0, rem)
                } else if lastObservedOSIdleSeconds >= 10 {
                    let rem = Int(ceil(idleTimeoutSeconds - lastObservedOSIdleSeconds))
                    remainingIdle = max(0, rem)
                } else {
                    remainingIdle = nil
                }

                let runtimeLatest = max(runtime.session.startedAt, max(runtime.lastUserActivityAt, runtime.lastAIActivityAt ?? runtime.session.startedAt))

                if let pid = runtime.session.projectId, let project = projectMap[pid] {
                    activeElapsedByProject[pid] = (elapsed, isAIWorking, runtime.session.triggerSource, runtimeLatest)
                    activeSnapshots.append(
                        ActiveSessionSnapshot(
                            sessionId: runtime.session.id,
                            projectId: pid,
                            projectName: project.name,
                            colorHex: project.colorHex,
                            isPending: false,
                            startedAt: runtime.session.startedAt,
                            elapsedSeconds: elapsed,
                            triggerSource: runtime.session.triggerSource,
                            isAIWorking: isAIWorking,
                            aiConversationIds: Array(runtime.activeAIConversations).sorted(),
                            secondsUntilIdleStop: remainingIdle,
                            summaryItems: runtime.session.effectiveSummaryItems
                        )
                    )
                } else {
                    activeSnapshots.append(
                        ActiveSessionSnapshot(
                            sessionId: runtime.session.id,
                            projectId: nil,
                            projectName: "AI Project Detecting...",
                            colorHex: "#6B7280",
                            isPending: true,
                            startedAt: runtime.session.startedAt,
                            elapsedSeconds: elapsed,
                            triggerSource: runtime.session.triggerSource,
                            isAIWorking: isAIWorking,
                            aiConversationIds: Array(runtime.activeAIConversations).sorted(),
                            secondsUntilIdleStop: remainingIdle,
                            summaryItems: runtime.session.effectiveSummaryItems
                        )
                    )
                }
            }

            activeSnapshots.sort { $0.startedAt > $1.startedAt }

            var summaries: [ProjectSummary] = []
            var grandTotal = 0
            for project in projects {
                let closed = closedDurations[project.id] ?? 0
                let activeInfo = activeElapsedByProject[project.id]
                let activeElapsed = activeInfo?.elapsed ?? 0
                let total = closed + activeElapsed
                grandTotal += total
                let lastUsed: Date?
                if let activeLast = activeInfo?.lastActivity {
                    lastUsed = max(activeLast, lastActivityMap[project.id] ?? activeLast)
                } else {
                    lastUsed = lastActivityMap[project.id]
                }
                summaries.append(
                    ProjectSummary(
                        project: project,
                        totalSeconds: total,
                        isRunning: activeInfo != nil,
                        activeElapsedSeconds: activeElapsed,
                        isAIWorking: activeInfo?.isAIWorking ?? false,
                        triggerSource: activeInfo?.source,
                        lastUsedAt: lastUsed
                    )
                )
            }

            // Default ordering: currently running first, then most recently used projects at the very top
            summaries.sort { lhs, rhs in
                if lhs.isRunning != rhs.isRunning {
                    return lhs.isRunning
                }
                let lhsDate = lhs.lastUsedAt ?? lhs.project.updatedAt
                let rhsDate = rhs.lastUsedAt ?? rhs.project.updatedAt
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.project.createdAt > rhs.project.createdAt
            }

            for snap in activeSnapshots where snap.isPending {
                grandTotal += snap.elapsedSeconds
            }

            return TimerStatusSnapshot(
                generatedAt: now,
                activeSessions: activeSnapshots,
                projects: summaries,
                grandTotalSeconds: grandTotal,
                resumeOffer: resumeOffer,
                idleTimeoutSeconds: Int(idleTimeoutSeconds),
                settings: settings
            )
        }
    }

    // MARK: - Private Helpers (must be called under lock)

    private func isUserDriven(_ source: TriggerSource) -> Bool {
        source == .manual || source == .autoResume || source == .appSwitch
    }

    private func resolveKnownConversationProjectLocked(conversationId: String, projects: [Project]) throws -> UUID? {
        if let mapped = conversationToProject[conversationId],
           projects.contains(where: { $0.id == mapped }) {
            return mapped
        }
        if let persisted = try store.fetchLatestProjectId(forConversationId: conversationId),
           projects.contains(where: { $0.id == persisted }) {
            conversationToProject[conversationId] = persisted
            return persisted
        }
        return nil
    }

    private func startProjectLocked(
        projectId: UUID,
        source: TriggerSource,
        conversationId: String?,
        markTurnActive: Bool,
        exclusive: Bool,
        note: String?
    ) throws -> TimeSession {
        guard let project = try store.fetchProject(id: projectId), !project.isArchived else {
            throw TaskTimerError.projectNotFound(projectId.uuidString)
        }
        let now = clock.now
        clearResumeOfferLocked()

        if exclusive {
            for key in Array(activeRuntimes.keys) {
                if case .project(let pid) = key, pid == projectId { continue }
                try stopKeyLocked(key: key, reason: .switched, at: now)
            }
        }

        let key = SessionKey.project(projectId)
        if var existing = activeRuntimes[key] {
            if isUserDriven(source) {
                existing.lastUserActivityAt = now
                if source == .manual {
                    existing.session.triggerSource = .manual
                }
            } else {
                existing.lastAIActivityAt = now
                if let conversationId, markTurnActive {
                    existing.activeAIConversations.insert(conversationId)
                }
            }
            activeRuntimes[key] = existing
            return existing.session
        }

        let session = TimeSession(
            projectId: projectId,
            isPending: false,
            startedAt: now,
            endedAt: nil,
            lastHeartbeatAt: now,
            durationSeconds: 0,
            triggerSource: source,
            stopReason: nil,
            aiConversationId: conversationId,
            note: note
        )
        try store.insertSession(session)

        var convSet: Set<String> = []
        if let conversationId, markTurnActive {
            convSet.insert(conversationId)
        }

        activeRuntimes[key] = ActiveRuntime(
            session: session,
            activeAIConversations: convSet,
            lastAIActivityAt: isUserDriven(source) ? nil : now,
            lastUserActivityAt: now,
            lastPersistedHeartbeatAt: now
        )
        return session
    }

    @discardableResult
    private func promotePendingOrStartLocked(
        conversationId: String,
        project: Project,
        source: TriggerSource,
        markTurnActive: Bool,
        note: String?
    ) throws -> TimeSession {
        conversationToProject[conversationId] = project.id
        let pendingKey = SessionKey.pending(conversationId)
        let projectKey = SessionKey.project(project.id)
        let now = clock.now

        if var pendingRuntime = activeRuntimes.removeValue(forKey: pendingKey) {
            if var existingProjectRuntime = activeRuntimes[projectKey] {
                try store.closeSession(
                    sessionId: pendingRuntime.session.id,
                    endedAt: now,
                    durationSeconds: 0,
                    stopReason: .switched
                )
                existingProjectRuntime.lastAIActivityAt = now
                if markTurnActive {
                    existingProjectRuntime.activeAIConversations.insert(conversationId)
                }
                activeRuntimes[projectKey] = existingProjectRuntime
                return existingProjectRuntime.session
            } else {
                try store.reassignSession(sessionId: pendingRuntime.session.id, projectId: project.id, note: note)
                pendingRuntime.session.projectId = project.id
                pendingRuntime.session.isPending = false
                pendingRuntime.session.triggerSource = source
                if let note { pendingRuntime.session.note = note }
                pendingRuntime.lastAIActivityAt = now
                if markTurnActive {
                    pendingRuntime.activeAIConversations.insert(conversationId)
                }
                activeRuntimes[projectKey] = pendingRuntime
                return pendingRuntime.session
            }
        }

        return try startProjectLocked(
            projectId: project.id,
            source: source,
            conversationId: conversationId,
            markTurnActive: markTurnActive,
            exclusive: false,
            note: note
        )
    }

    private func findOrCreateProjectLocked(
        name: String,
        workspacePath: String?,
        keywords: [String],
        createIfMissing: Bool
    ) throws -> (Project, Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TaskTimerError.invalidInput("Project name must not be empty.")
        }

        let allExisting = try store.fetchProjects(includeArchived: true)
        let safeWorkspacePath: String?
        if let workspacePath, !workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let norm = ProjectMatcher.normalizePath(workspacePath)
            safeWorkspacePath = ProjectMatcher.isGenericContainerPath(norm, existingProjects: allExisting) ? nil : norm
        } else {
            safeWorkspacePath = nil
        }

        if var existing = try store.fetchProject(named: trimmed) {
            var changed = false
            if existing.isArchived {
                existing.isArchived = false
                changed = true
            }
            if let norm = safeWorkspacePath, !existing.workspacePaths.contains(norm) {
                existing.workspacePaths.append(norm)
                existing.workspacePaths.sort()
                changed = true
            }
            for kw in keywords {
                let t = kw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !existing.keywords.contains(t) {
                    existing.keywords.append(t)
                    existing.keywords.sort()
                    changed = true
                }
            }
            if changed {
                existing.updatedAt = clock.now
                try store.updateProject(existing)
            }
            return (existing, false)
        }

        guard createIfMissing else {
            throw TaskTimerError.projectNotFound(trimmed)
        }

        let colorHex = ProjectColorPalette.colorHex(forIndex: allExisting.count)
        let paths = safeWorkspacePath.map { [$0] } ?? []
        let cleanKeywords = Array(Set(keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        let now = clock.now
        let created = Project(
            name: trimmed,
            colorHex: colorHex,
            workspacePaths: paths,
            keywords: cleanKeywords,
            associatedApps: [],
            isArchived: false,
            createdAt: now,
            updatedAt: now
        )
        try store.insertProject(created)
        return (created, true)
    }

    @discardableResult
    private func stopProjectLocked(projectId: UUID, reason: StopReason, at stopTime: Date) throws -> TimeSession? {
        try stopKeyLocked(key: .project(projectId), reason: reason, at: stopTime)
    }

    @discardableResult
    private func stopAllLocked(reason: StopReason, at stopTime: Date) throws -> [TimeSession] {
        var closed: [TimeSession] = []
        for key in Array(activeRuntimes.keys) {
            if let session = try stopKeyLocked(key: key, reason: reason, at: stopTime) {
                closed.append(session)
            }
        }
        return closed
    }

    @discardableResult
    private func stopKeyLocked(key: SessionKey, reason: StopReason, at stopTime: Date) throws -> TimeSession? {
        guard var runtime = activeRuntimes.removeValue(forKey: key) else {
            return nil
        }
        let clampedEnd = max(runtime.session.startedAt, stopTime)
        let duration = max(0, Int(floor(clampedEnd.timeIntervalSince(runtime.session.startedAt))))
        try store.closeSession(
            sessionId: runtime.session.id,
            endedAt: clampedEnd,
            durationSeconds: duration,
            stopReason: reason
        )
        runtime.session.endedAt = clampedEnd
        runtime.session.lastHeartbeatAt = clampedEnd
        runtime.session.durationSeconds = duration
        runtime.session.stopReason = reason
        return runtime.session
    }

    private func effectiveLastActivity(
        for runtime: ActiveRuntime,
        now: Date,
        osIdleSeconds: TimeInterval,
        tracksUserInput: Bool
    ) -> Date {
        var candidates: [Date] = [runtime.session.startedAt]
        if let lastAI = runtime.lastAIActivityAt {
            candidates.append(lastAI)
        }
        if tracksUserInput {
            candidates.append(runtime.lastUserActivityAt)
            if osIdleSeconds < idleTimeoutSeconds {
                candidates.append(now.addingTimeInterval(-max(0, osIdleSeconds)))
            }
        }
        let latest = candidates.max() ?? runtime.session.startedAt
        return min(now, max(runtime.session.startedAt, latest))
    }

    private func isAssociatedAppFrontmost(
        project: Project?,
        frontmostAppName: String?,
        frontmostBundleId: String?
    ) -> Bool {
        guard let project, !project.associatedApps.isEmpty else { return false }
        let targets = [frontmostBundleId, frontmostAppName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !targets.isEmpty else { return false }
        return project.associatedApps.contains { app in
            targets.contains(app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    private static func cleanSummaryItems(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in items {
            let trimmed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^[・\\-\\*•]\\s*", with: "", options: .regularExpression)
            if !trimmed.isEmpty && !seen.contains(trimmed) {
                seen.insert(trimmed)
                result.append(trimmed)
            }
        }
        return result
    }

    private static func mergeSummaryItems(existing: [String], adding: [String]) -> [String] {
        var result = cleanSummaryItems(existing)
        for item in cleanSummaryItems(adding) where !result.contains(item) {
            result.append(item)
        }
        return result
    }

    private func recordResumeOfferLocked(
        projects: [(UUID, String)],
        reason: StopReason,
        stoppedAt: Date,
        allowAutoResume: Bool = true
    ) {
        if var existing = resumeOffer, !existing.hasNotified {
            var existingSet = Set(existing.projectIds)
            for (pid, name) in projects where !existingSet.contains(pid) {
                existing.projectIds.append(pid)
                existing.projectNames.append(name)
                existingSet.insert(pid)
            }
            existing.allowAutoResume = existing.allowAutoResume || allowAutoResume
            resumeOffer = existing
        } else {
            resumeOffer = ResumeOffer(
                projectIds: projects.map(\.0),
                projectNames: projects.map(\.1),
                stopReason: reason,
                stoppedAt: stoppedAt,
                hasNotified: false,
                allowAutoResume: allowAutoResume
            )
        }
    }

    private func clearResumeOfferLocked() {
        resumeOffer = nil
        awaitingUserReturnForResumeOffer = false
    }
}
