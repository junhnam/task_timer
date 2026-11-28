import Foundation

public struct CreateProjectRequest: Codable, Sendable {
    public let name: String
    public let colorHex: String?
    public let workspacePaths: [String]?
    public let keywords: [String]?
    public let associatedApps: [String]?

    public init(
        name: String,
        colorHex: String? = nil,
        workspacePaths: [String]? = nil,
        keywords: [String]? = nil,
        associatedApps: [String]? = nil
    ) {
        self.name = name
        self.colorHex = colorHex
        self.workspacePaths = workspacePaths
        self.keywords = keywords
        self.associatedApps = associatedApps
    }
}

public struct UpdateProjectRequest: Codable, Sendable {
    public let name: String?
    public let colorHex: String?
    public let workspacePaths: [String]?
    public let keywords: [String]?
    public let associatedApps: [String]?
    public let isArchived: Bool?

    public init(
        name: String? = nil,
        colorHex: String? = nil,
        workspacePaths: [String]? = nil,
        keywords: [String]? = nil,
        associatedApps: [String]? = nil,
        isArchived: Bool? = nil
    ) {
        self.name = name
        self.colorHex = colorHex
        self.workspacePaths = workspacePaths
        self.keywords = keywords
        self.associatedApps = associatedApps
        self.isArchived = isArchived
    }
}

public struct CreateSessionRequest: Codable, Sendable {
    public let projectId: UUID
    public let startedAt: Date
    public let endedAt: Date
    public let note: String?
    public let summaryItems: [String]?

    public init(projectId: UUID, startedAt: Date, endedAt: Date, note: String? = nil, summaryItems: [String]? = nil) {
        self.projectId = projectId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.note = note
        self.summaryItems = summaryItems
    }
}

public struct UpdateSessionRequest: Codable, Sendable {
    public let projectId: UUID?
    public let startedAt: Date?
    public let endedAt: Date?
    public let note: String?
    public let summaryItems: [String]?

    public init(
        projectId: UUID? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        note: String? = nil,
        summaryItems: [String]? = nil
    ) {
        self.projectId = projectId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.note = note
        self.summaryItems = summaryItems
    }
}

public struct AppendSummaryRequest: Codable, Sendable {
    public let projectName: String?
    public let projectId: UUID?
    public let conversationId: String?
    public let items: [String]

    public init(projectName: String? = nil, projectId: UUID? = nil, conversationId: String? = nil, items: [String]) {
        self.projectName = projectName
        self.projectId = projectId
        self.conversationId = conversationId
        self.items = items
    }
}

public struct StartTimerRequest: Codable, Sendable {
    public let projectId: UUID?
    public let projectName: String?
    public let createIfMissing: Bool?
    public let workspacePath: String?
    public let keywords: [String]?
    public let exclusive: Bool?
    public let source: TriggerSource?
    public let note: String?

    public init(
        projectId: UUID? = nil,
        projectName: String? = nil,
        createIfMissing: Bool? = true,
        workspacePath: String? = nil,
        keywords: [String]? = nil,
        exclusive: Bool? = false,
        source: TriggerSource? = .manual,
        note: String? = nil
    ) {
        self.projectId = projectId
        self.projectName = projectName
        self.createIfMissing = createIfMissing
        self.workspacePath = workspacePath
        self.keywords = keywords
        self.exclusive = exclusive
        self.source = source
        self.note = note
    }
}

public struct StopTimerRequest: Codable, Sendable {
    public let projectId: UUID?
    public let projectName: String?
    public let all: Bool?

    public init(projectId: UUID? = nil, projectName: String? = nil, all: Bool? = nil) {
        self.projectId = projectId
        self.projectName = projectName
        self.all = all
    }
}

public struct AISessionStartRequest: Codable, Sendable {
    public let conversationId: String
    public let cwd: String?
    public let workspacePaths: [String]?
    public let prompt: String?

    public init(conversationId: String, cwd: String? = nil, workspacePaths: [String]? = nil, prompt: String? = nil) {
        self.conversationId = conversationId
        self.cwd = cwd
        self.workspacePaths = workspacePaths
        self.prompt = prompt
    }
}

public struct AIActivityRequest: Codable, Sendable {
    public let conversationId: String
    public let cwd: String?
    public let workspacePaths: [String]?
    public let prompt: String?
    public let toolPath: String?
    public let markTurnActive: Bool?
    public let summaryItems: [String]?

    public init(
        conversationId: String,
        cwd: String? = nil,
        workspacePaths: [String]? = nil,
        prompt: String? = nil,
        toolPath: String? = nil,
        markTurnActive: Bool? = true,
        summaryItems: [String]? = nil
    ) {
        self.conversationId = conversationId
        self.cwd = cwd
        self.workspacePaths = workspacePaths
        self.prompt = prompt
        self.toolPath = toolPath
        self.markTurnActive = markTurnActive
        self.summaryItems = summaryItems
    }
}

public struct AIResolveRequest: Codable, Sendable {
    public let conversationId: String?
    public let projectName: String
    public let workspacePath: String?
    public let keywords: [String]?
    public let createIfMissing: Bool?
    public let exclusive: Bool?
    public let note: String?
    public let summaryItems: [String]?

    public init(
        conversationId: String? = nil,
        projectName: String,
        workspacePath: String? = nil,
        keywords: [String]? = nil,
        createIfMissing: Bool? = true,
        exclusive: Bool? = false,
        note: String? = nil,
        summaryItems: [String]? = nil
    ) {
        self.conversationId = conversationId
        self.projectName = projectName
        self.workspacePath = workspacePath
        self.keywords = keywords
        self.createIfMissing = createIfMissing
        self.exclusive = exclusive
        self.note = note
        self.summaryItems = summaryItems
    }
}

public struct AITurnEndRequest: Codable, Sendable {
    public let conversationId: String

    public init(conversationId: String) {
        self.conversationId = conversationId
    }
}

public struct StartTimerResponse: Codable, Sendable {
    public let project: Project
    public let session: TimeSession
    public let created: Bool
    public let status: TimerStatusSnapshot

    public init(project: Project, session: TimeSession, created: Bool, status: TimerStatusSnapshot) {
        self.project = project
        self.session = session
        self.created = created
        self.status = status
    }
}

public struct StopTimerResponse: Codable, Sendable {
    public let stoppedCount: Int
    public let status: TimerStatusSnapshot

    public init(stoppedCount: Int, status: TimerStatusSnapshot) {
        self.stoppedCount = stoppedCount
        self.status = status
    }
}

public struct HealthResponse: Codable, Sendable {
    public let ok: Bool
    public let version: String

    public init(ok: Bool = true, version: String = "0.2.0") {
        self.ok = ok
        self.version = version
    }
}

public struct SimpleOKResponse: Codable, Sendable {
    public let ok: Bool

    public init(ok: Bool = true) {
        self.ok = ok
    }
}

public struct SyncNowRequest: Codable, Sendable {
    public let remoteURL: String?

    public init(remoteURL: String? = nil) {
        self.remoteURL = remoteURL
    }
}

public struct APIErrorResponse: Codable, Sendable {
    public let error: String

    public init(error: String) {
        self.error = error
    }
}

public enum TaskTimerJSON {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
