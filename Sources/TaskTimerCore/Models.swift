import Foundation

public enum TriggerSource: String, Codable, Sendable, Equatable {
    case manual = "manual"
    case aiHook = "ai_hook"
    case aiMcp = "ai_mcp"
    case autoResume = "auto_resume"
    case appSwitch = "app_switch"
}

public enum StopReason: String, Codable, Sendable, Equatable {
    case manual = "manual"
    case idleTimeout = "idle_timeout"
    case sleep = "sleep"
    case screenLock = "screen_lock"
    case switched = "switched"
    case crashRecovery = "crash_recovery"
}

public struct AutoControlSettings: Codable, Sendable, Equatable {
    public var idleTimeoutSeconds: Int
    public var stopOnSleepAndLock: Bool
    public var autoResumeOnReturn: Bool
    public var autoResumeMaxGapSeconds: Int
    public var autoResumeOnAppSwitch: Bool

    public init(
        idleTimeoutSeconds: Int = Int(TaskTimerConfig.idleTimeoutSeconds),
        stopOnSleepAndLock: Bool = true,
        autoResumeOnReturn: Bool = true,
        autoResumeMaxGapSeconds: Int = 3600,
        autoResumeOnAppSwitch: Bool = true
    ) {
        self.idleTimeoutSeconds = max(5, idleTimeoutSeconds)
        self.stopOnSleepAndLock = stopOnSleepAndLock
        self.autoResumeOnReturn = autoResumeOnReturn
        self.autoResumeMaxGapSeconds = max(60, autoResumeMaxGapSeconds)
        self.autoResumeOnAppSwitch = autoResumeOnAppSwitch
    }
}

public struct Project: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var name: String
    public var colorHex: String
    public var workspacePaths: [String]
    public var keywords: [String]
    public var associatedApps: [String]
    public var isArchived: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = ProjectColorPalette.defaultColorHex,
        workspacePaths: [String] = [],
        keywords: [String] = [],
        associatedApps: [String] = [],
        isArchived: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.workspacePaths = workspacePaths
        self.keywords = keywords
        self.associatedApps = associatedApps
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct TimeSession: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var projectId: UUID?
    public var isPending: Bool
    public var startedAt: Date
    public var endedAt: Date?
    public var lastHeartbeatAt: Date
    public var durationSeconds: Int
    public var triggerSource: TriggerSource
    public var stopReason: StopReason?
    public var aiConversationId: String?
    public var note: String?
    public var summaryItems: [String]

    public init(
        id: UUID = UUID(),
        projectId: UUID?,
        isPending: Bool = false,
        startedAt: Date,
        endedAt: Date? = nil,
        lastHeartbeatAt: Date? = nil,
        durationSeconds: Int = 0,
        triggerSource: TriggerSource = .manual,
        stopReason: StopReason? = nil,
        aiConversationId: String? = nil,
        note: String? = nil,
        summaryItems: [String] = []
    ) {
        self.id = id
        self.projectId = projectId
        self.isPending = isPending
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lastHeartbeatAt = lastHeartbeatAt ?? startedAt
        self.durationSeconds = durationSeconds
        self.triggerSource = triggerSource
        self.stopReason = stopReason
        self.aiConversationId = aiConversationId
        self.note = note
        self.summaryItems = summaryItems
    }

    public var effectiveSummaryItems: [String] {
        if !summaryItems.isEmpty {
            return summaryItems
        }
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [note.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return []
    }
}

public struct ActiveSessionSnapshot: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID { sessionId }
    public let sessionId: UUID
    public let projectId: UUID?
    public let projectName: String
    public let colorHex: String
    public let isPending: Bool
    public let startedAt: Date
    public let elapsedSeconds: Int
    public let triggerSource: TriggerSource
    public let isAIWorking: Bool
    public let aiConversationIds: [String]
    public let secondsUntilIdleStop: Int?
    public let summaryItems: [String]

    public var formattedElapsed: String {
        DurationFormatter.format(elapsedSeconds)
    }

    public init(
        sessionId: UUID,
        projectId: UUID?,
        projectName: String,
        colorHex: String,
        isPending: Bool,
        startedAt: Date,
        elapsedSeconds: Int,
        triggerSource: TriggerSource,
        isAIWorking: Bool,
        aiConversationIds: [String],
        secondsUntilIdleStop: Int? = nil,
        summaryItems: [String] = []
    ) {
        self.sessionId = sessionId
        self.projectId = projectId
        self.projectName = projectName
        self.colorHex = colorHex
        self.isPending = isPending
        self.startedAt = startedAt
        self.elapsedSeconds = elapsedSeconds
        self.triggerSource = triggerSource
        self.isAIWorking = isAIWorking
        self.aiConversationIds = aiConversationIds
        self.secondsUntilIdleStop = secondsUntilIdleStop
        self.summaryItems = summaryItems
    }
}

public struct ProjectSummary: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID { project.id }
    public let project: Project
    public let totalSeconds: Int
    public let isRunning: Bool
    public let activeElapsedSeconds: Int
    public let isAIWorking: Bool
    public let triggerSource: TriggerSource?

    public var formattedTotal: String {
        DurationFormatter.format(totalSeconds)
    }

    public var formattedActiveElapsed: String {
        DurationFormatter.format(activeElapsedSeconds)
    }

    public init(
        project: Project,
        totalSeconds: Int,
        isRunning: Bool,
        activeElapsedSeconds: Int,
        isAIWorking: Bool,
        triggerSource: TriggerSource?
    ) {
        self.project = project
        self.totalSeconds = totalSeconds
        self.isRunning = isRunning
        self.activeElapsedSeconds = activeElapsedSeconds
        self.isAIWorking = isAIWorking
        self.triggerSource = triggerSource
    }
}

public struct ResumeOffer: Codable, Sendable, Equatable {
    public let id: UUID
    public var projectIds: [UUID]
    public var projectNames: [String]
    public let stopReason: StopReason
    public let stoppedAt: Date
    public var hasNotified: Bool
    public var allowAutoResume: Bool

    public init(
        id: UUID = UUID(),
        projectIds: [UUID],
        projectNames: [String],
        stopReason: StopReason,
        stoppedAt: Date,
        hasNotified: Bool = false,
        allowAutoResume: Bool = true
    ) {
        self.id = id
        self.projectIds = projectIds
        self.projectNames = projectNames
        self.stopReason = stopReason
        self.stoppedAt = stoppedAt
        self.hasNotified = hasNotified
        self.allowAutoResume = allowAutoResume
    }
}

public struct AutoResumeNotificationInfo: Codable, Sendable, Equatable {
    public let id: UUID
    public let projectIds: [UUID]
    public let projectNames: [String]
    public let triggerSource: TriggerSource
    public let resumedAt: Date

    public init(
        id: UUID = UUID(),
        projectIds: [UUID],
        projectNames: [String],
        triggerSource: TriggerSource,
        resumedAt: Date
    ) {
        self.id = id
        self.projectIds = projectIds
        self.projectNames = projectNames
        self.triggerSource = triggerSource
        self.resumedAt = resumedAt
    }
}

public struct TimerStatusSnapshot: Codable, Sendable, Equatable {
    public let generatedAt: Date
    public let activeSessions: [ActiveSessionSnapshot]
    public let projects: [ProjectSummary]
    public let grandTotalSeconds: Int
    public let resumeOffer: ResumeOffer?
    public let idleTimeoutSeconds: Int
    public let settings: AutoControlSettings

    public var formattedGrandTotal: String {
        DurationFormatter.format(grandTotalSeconds)
    }

    public init(
        generatedAt: Date,
        activeSessions: [ActiveSessionSnapshot],
        projects: [ProjectSummary],
        grandTotalSeconds: Int,
        resumeOffer: ResumeOffer?,
        idleTimeoutSeconds: Int,
        settings: AutoControlSettings = AutoControlSettings()
    ) {
        self.generatedAt = generatedAt
        self.activeSessions = activeSessions
        self.projects = projects
        self.grandTotalSeconds = grandTotalSeconds
        self.resumeOffer = resumeOffer
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.settings = settings
    }
}

// MARK: - Phase 2: Date-based Log Analytics & Task Summary Models

public struct ProjectPeriodTotal: Identifiable, Codable, Sendable, Equatable {
    public var id: String { projectId?.uuidString ?? "pending" }
    public let projectId: UUID?
    public let projectName: String
    public let colorHex: String
    public let totalSeconds: Int

    public var formattedTotal: String {
        DurationFormatter.format(totalSeconds)
    }

    public init(projectId: UUID?, projectName: String, colorHex: String, totalSeconds: Int) {
        self.projectId = projectId
        self.projectName = projectName
        self.colorHex = colorHex
        self.totalSeconds = totalSeconds
    }
}

public struct ProjectTaskSummaryGroup: Identifiable, Codable, Sendable, Equatable {
    public var id: String { projectId?.uuidString ?? projectName }
    public let projectId: UUID?
    public let projectName: String
    public let colorHex: String
    public let items: [String]

    public init(projectId: UUID?, projectName: String, colorHex: String, items: [String]) {
        self.projectId = projectId
        self.projectName = projectName
        self.colorHex = colorHex
        self.items = items
    }
}

public struct DailyLogSummary: Identifiable, Codable, Sendable, Equatable {
    public var id: String { dateKey }
    public let dateKey: String
    public let date: Date
    public let totalSeconds: Int
    public let sessionCount: Int
    public let byProject: [ProjectPeriodTotal]
    public let taskSummaries: [ProjectTaskSummaryGroup]

    public var formattedTotal: String {
        DurationFormatter.format(totalSeconds)
    }

    public init(
        dateKey: String,
        date: Date,
        totalSeconds: Int,
        sessionCount: Int,
        byProject: [ProjectPeriodTotal],
        taskSummaries: [ProjectTaskSummaryGroup] = []
    ) {
        self.dateKey = dateKey
        self.date = date
        self.totalSeconds = totalSeconds
        self.sessionCount = sessionCount
        self.byProject = byProject
        self.taskSummaries = taskSummaries
    }
}

public struct SessionLogEntry: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID { session.id }
    public let session: TimeSession
    public let projectName: String
    public let colorHex: String
    public let effectiveDurationSeconds: Int
    public let isRunning: Bool

    public var formattedDuration: String {
        DurationFormatter.format(effectiveDurationSeconds)
    }

    public var summaryItems: [String] {
        session.effectiveSummaryItems
    }

    public init(
        session: TimeSession,
        projectName: String,
        colorHex: String,
        effectiveDurationSeconds: Int,
        isRunning: Bool
    ) {
        self.session = session
        self.projectName = projectName
        self.colorHex = colorHex
        self.effectiveDurationSeconds = effectiveDurationSeconds
        self.isRunning = isRunning
    }
}

public struct LogsReport: Codable, Sendable, Equatable {
    public let fromDateKey: String
    public let toDateKey: String
    public let totalSeconds: Int
    public let activeDays: Int
    public let averageActiveDaySeconds: Int
    public let dailySummaries: [DailyLogSummary]
    public let projectTotals: [ProjectPeriodTotal]
    public let taskSummaries: [ProjectTaskSummaryGroup]
    public let sessions: [SessionLogEntry]

    public var formattedTotal: String {
        DurationFormatter.format(totalSeconds)
    }

    public var formattedAverageActiveDay: String {
        DurationFormatter.format(averageActiveDaySeconds)
    }

    public init(
        fromDateKey: String,
        toDateKey: String,
        totalSeconds: Int,
        activeDays: Int,
        averageActiveDaySeconds: Int,
        dailySummaries: [DailyLogSummary],
        projectTotals: [ProjectPeriodTotal],
        taskSummaries: [ProjectTaskSummaryGroup] = [],
        sessions: [SessionLogEntry]
    ) {
        self.fromDateKey = fromDateKey
        self.toDateKey = toDateKey
        self.totalSeconds = totalSeconds
        self.activeDays = activeDays
        self.averageActiveDaySeconds = averageActiveDaySeconds
        self.dailySummaries = dailySummaries
        self.projectTotals = projectTotals
        self.taskSummaries = taskSummaries
        self.sessions = sessions
    }
}

public enum DurationFormatter {
    public static func format(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }
}

public enum ProjectColorPalette {
    public static let colors: [String] = [
        "#2563EB",
        "#059669",
        "#D97706",
        "#DC2626",
        "#7C3AED",
        "#0891B2",
        "#DB2777",
        "#4F46E5"
    ]

    public static var defaultColorHex: String { colors[0] }

    public static func colorHex(forIndex index: Int) -> String {
        colors[abs(index) % colors.count]
    }
}

public enum TaskTimerConfig {
    public static let defaultPort: UInt16 = 17420
    public static let defaultIdleTimeoutSeconds: TimeInterval = 300
    public static let defaultAITurnMaxSilenceSeconds: TimeInterval = 600
    public static let checkpointIntervalSeconds: TimeInterval = 30

    public static var serverPort: UInt16 {
        if let raw = ProcessInfo.processInfo.environment["TASK_TIMER_PORT"],
           let parsed = UInt16(raw), parsed > 0 {
            return parsed
        }
        return defaultPort
    }

    public static var idleTimeoutSeconds: TimeInterval {
        if let raw = ProcessInfo.processInfo.environment["TASK_TIMER_IDLE_SECONDS"],
           let parsed = TimeInterval(raw), parsed >= 5 {
            return parsed
        }
        return defaultIdleTimeoutSeconds
    }

    public static func defaultDatabaseURL() -> URL {
        let fm = FileManager.default
        let baseDir: URL
        if let customDir = ProcessInfo.processInfo.environment["TASK_TIMER_DATA_DIR"], !customDir.isEmpty {
            baseDir = URL(fileURLWithPath: (customDir as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("TaskTimer", isDirectory: true)
        }
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        return baseDir.appendingPathComponent("task_timer.sqlite")
    }
}

public enum TaskTimerError: Error, LocalizedError, Sendable, Equatable {
    case databaseError(String)
    case projectNotFound(String)
    case sessionNotFound(String)
    case duplicateProjectName(String)
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case .databaseError(let message): return "Database error: \(message)"
        case .projectNotFound(let id): return "Project not found: \(id)"
        case .sessionNotFound(let id): return "Session not found: \(id)"
        case .duplicateProjectName(let name): return "Project already exists: \(name)"
        case .invalidInput(let message): return "Invalid input: \(message)"
        }
    }
}
