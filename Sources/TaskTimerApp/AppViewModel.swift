import AppKit
import Foundation
import Observation
import TaskTimerCore
import TaskTimerServer

enum DashboardTab: String, CaseIterable, Identifiable {
    case projects = "プロジェクト"
    case logs = "日時別ログ"
    case settings = "自動制御設定"

    var id: String { rawValue }
}

@MainActor
@Observable
final class AppViewModel {
    private(set) var snapshot: TimerStatusSnapshot
    private(set) var syncStatus: SyncStatusSnapshot
    private(set) var serverRunning: Bool = false
    private(set) var serverPort: UInt16 = TaskTimerConfig.serverPort
    private(set) var lastErrorMessage: String?
    private(set) var recentAutoResume: AutoResumeNotificationInfo?
    private(set) var dataVersion: Int = 0
    var selectedDashboardTab: DashboardTab = .projects

    private let engine: TimerEngine
    private let syncManager: SyncManager
    private let server: LocalHTTPServer
    private let activityMonitor = SystemActivityMonitor()
    private let notificationManager = NotificationManager()
    private var lastAutoSyncTriggeredAt: Date = .distantPast
    private var lastPeriodicSyncCheckedAt: Date = Date()

    init() {
        let dbURL = TaskTimerConfig.defaultDatabaseURL()
        let store: SQLiteStore
        do {
            store = try SQLiteStore(databaseURL: dbURL)
        } catch {
            store = try! SQLiteStore(inMemory: true)
            self.lastErrorMessage = "DB初期化エラー（一時モードで起動）: \(error.localizedDescription)"
        }

        let engine = TimerEngine(store: store)
        let syncManager = SyncManager(store: store)
        self.engine = engine
        self.syncManager = syncManager
        self.server = LocalHTTPServer(engine: engine, syncManager: syncManager, port: TaskTimerConfig.serverPort)
        self.syncStatus = syncManager.statusSnapshot()
        self.snapshot = (try? engine.statusSnapshot()) ?? TimerStatusSnapshot(
            generatedAt: Date(),
            activeSessions: [],
            projects: [],
            grandTotalSeconds: 0,
            resumeOffer: nil,
            idleTimeoutSeconds: Int(TaskTimerConfig.idleTimeoutSeconds)
        )

        setupLifecycle()
    }

    private func setupLifecycle() {
        _ = try? engine.recoverUnclosedSessions()

        engine.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch event {
                case .stateChanged:
                    self.dataVersion &+= 1
                    self.refresh()
                case .sessionCompleted:
                    self.triggerAutoSyncIfEligible(reason: "session_completed")
                case .resumeReminderTriggered(let offer):
                    self.notificationManager.sendResumeReminder(offer: offer)
                    self.refresh()
                case .autoResumed(let info):
                    self.recentAutoResume = info
                    self.notificationManager.sendAutoResumedNotification(info: info)
                    self.dataVersion &+= 1
                    self.refresh()
                }
            }
        }

        notificationManager.configure(
            onResume: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.resumeFromOffer()
                }
            },
            onDismiss: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.dismissResumeOffer()
                }
            },
            onUndoAutoResume: { [weak self] ids in
                Task { @MainActor [weak self] in
                    self?.undoAutoResume(projectIds: ids)
                }
            }
        )

        do {
            try server.start()
            serverRunning = true
            serverPort = server.actualPort
        } catch {
            serverRunning = false
            lastErrorMessage = "ローカルAPI起動失敗 (port \(TaskTimerConfig.serverPort)): \(error.localizedDescription)"
        }

        activityMonitor.start(
            onTick: { [weak self] osIdle, frontName, frontBundle in
                guard let self else { return }
                try? self.engine.evaluateTick(
                    osIdleSeconds: osIdle,
                    frontmostAppName: frontName,
                    frontmostBundleId: frontBundle
                )
                if let banner = self.recentAutoResume, Date().timeIntervalSince(banner.resumedAt) > 60 {
                    self.recentAutoResume = nil
                }
                self.checkPeriodicSync()
                self.refresh()
            },
            onSleep: { [weak self] in
                guard let self else { return }
                try? self.engine.handleSleep()
                self.refresh()
            },
            onWake: { [weak self] in
                guard let self else { return }
                self.engine.handleWake()
                self.refresh()
            },
            onScreenLock: { [weak self] in
                guard let self else { return }
                try? self.engine.handleScreenLock()
                self.refresh()
            },
            onScreenUnlock: { [weak self] in
                guard let self else { return }
                self.engine.handleScreenUnlock()
                self.refresh()
            },
            onAppActivated: { [weak self] bundleId, appName in
                guard let self else { return }
                _ = try? self.engine.handleAppActivated(bundleIdentifier: bundleId, appName: appName)
                self.refresh()
            }
        )

        refresh()
    }

    func shutdown() {
        activityMonitor.stop()
        _ = try? engine.stopAll(reason: .manual)
        server.stop()
    }

    func refresh() {
        if let updated = try? engine.statusSnapshot() {
            self.snapshot = updated
        }
        self.syncStatus = syncManager.statusSnapshot()
    }

    // MARK: - Phase 3: GitHub Private Repo Sync

    func updateSyncSettings(_ newSettings: SyncSettings) {
        do {
            _ = try syncManager.updateSettings(newSettings)
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func syncNow() {
        let manager = syncManager
        guard !manager.statusSnapshot().isSyncing else { return }
        syncStatus = SyncStatusSnapshot(
            settings: syncStatus.settings,
            isSyncing: true,
            lastResult: syncStatus.lastResult,
            lastError: nil,
            localDatabaseBytes: syncStatus.localDatabaseBytes
        )
        Task.detached(priority: .utility) {
            let syncError: String?
            do {
                _ = try manager.syncNow()
                syncError = nil
            } catch {
                syncError = error.localizedDescription
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.lastAutoSyncTriggeredAt = Date()
                self.lastPeriodicSyncCheckedAt = Date()
                if let syncError {
                    self.lastErrorMessage = syncError
                } else {
                    self.lastErrorMessage = nil
                }
                self.dataVersion &+= 1
                self.refresh()
            }
        }
    }

    private func triggerAutoSyncIfEligible(reason: String) {
        let s = syncManager.currentSettings()
        guard s.enabled, !s.resolvedRemoteURL.isEmpty, s.autoSyncOnStop else { return }
        // Debounce rapid stops (minimum 30s between automatic syncs)
        guard Date().timeIntervalSince(lastAutoSyncTriggeredAt) >= 30 else { return }
        lastAutoSyncTriggeredAt = Date()
        _ = reason
        syncNow()
    }

    private func checkPeriodicSync() {
        let s = syncManager.currentSettings()
        guard s.enabled, !s.resolvedRemoteURL.isEmpty else { return }
        let interval = TimeInterval(max(5, s.autoSyncIntervalMinutes) * 60)
        guard Date().timeIntervalSince(lastPeriodicSyncCheckedAt) >= interval else { return }
        lastPeriodicSyncCheckedAt = Date()
        syncNow()
    }

    // MARK: - Computed Labels

    var menuBarTitle: String {
        let active = snapshot.activeSessions
        if active.isEmpty {
            return snapshot.resumeOffer != nil ? "再開可" : ""
        }
        if active.count == 1, let first = active.first {
            let shortName = first.projectName.count > 14
                ? String(first.projectName.prefix(13)) + "…"
                : first.projectName
            return "\(shortName) \(first.formattedElapsed)"
        }
        let sumActive = active.reduce(0) { $0 + $1.elapsedSeconds }
        return "\(active.count)件稼働 \(DurationFormatter.format(sumActive))"
    }

    var menuBarIconName: String {
        if !snapshot.activeSessions.isEmpty {
            return "timer.circle.fill"
        }
        if snapshot.resumeOffer != nil {
            return "bell.badge.circle.fill"
        }
        return "timer"
    }

    // MARK: - Project & Timer Actions

    func createProject(
        name: String,
        colorHex: String? = nil,
        workspacePaths: [String] = [],
        keywords: [String] = [],
        associatedApps: [String] = []
    ) {
        do {
            _ = try engine.createProject(
                name: name,
                colorHex: colorHex,
                workspacePaths: workspacePaths,
                keywords: keywords,
                associatedApps: associatedApps
            )
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateProject(
        id: UUID,
        name: String,
        colorHex: String,
        workspacePaths: [String],
        keywords: [String],
        associatedApps: [String]
    ) {
        do {
            _ = try engine.updateProject(
                id: id,
                name: name,
                colorHex: colorHex,
                workspacePaths: workspacePaths,
                keywords: keywords,
                associatedApps: associatedApps
            )
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteProject(id: UUID) {
        do {
            try engine.deleteProject(id: id)
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func toggleProject(id: UUID) {
        let isRunning = snapshot.projects.first(where: { $0.id == id })?.isRunning ?? false
        do {
            if isRunning {
                _ = try engine.stopProject(projectId: id, reason: .manual)
            } else {
                _ = try engine.startProject(projectId: id, source: .manual, exclusive: false)
            }
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func switchExclusive(to id: UUID) {
        do {
            _ = try engine.startProject(projectId: id, source: .manual, exclusive: true)
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stopProject(id: UUID) {
        do {
            _ = try engine.stopProject(projectId: id, reason: .manual)
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stopAll() {
        do {
            _ = try engine.stopAll(reason: .manual)
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func resumeFromOffer() {
        do {
            _ = try engine.resumeFromOffer()
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func dismissResumeOffer() {
        engine.dismissResumeOffer()
        refresh()
    }

    func undoAutoResume(projectIds: [UUID]) {
        do {
            try engine.undoAutoResume(projectIds: projectIds)
            recentAutoResume = nil
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func dismissAutoResumeBanner() {
        recentAutoResume = nil
    }

    // MARK: - Phase 2: Logs & Settings Actions

    func fetchLogs(from startDate: Date, toInclusive endDate: Date, projectId: UUID? = nil) -> LogsReport {
        do {
            return try engine.logsReport(from: startDate, toInclusive: endDate, projectId: projectId)
        } catch {
            lastErrorMessage = error.localizedDescription
            return LogsReport(
                fromDateKey: LogAnalytics.dateKey(for: startDate),
                toDateKey: LogAnalytics.dateKey(for: endDate),
                totalSeconds: 0,
                activeDays: 0,
                averageActiveDaySeconds: 0,
                dailySummaries: [],
                projectTotals: [],
                sessions: []
            )
        }
    }

    func fetchAllTimeLogs(projectId: UUID? = nil) -> LogsReport {
        do {
            return try engine.allTimeLogsReport(projectId: projectId)
        } catch {
            lastErrorMessage = error.localizedDescription
            let todayKey = LogAnalytics.dateKey(for: Date())
            return LogsReport(
                fromDateKey: todayKey,
                toDateKey: todayKey,
                totalSeconds: 0,
                activeDays: 0,
                averageActiveDaySeconds: 0,
                dailySummaries: [],
                projectTotals: [],
                sessions: []
            )
        }
    }

    func addManualSession(projectId: UUID, startedAt: Date, endedAt: Date, note: String?, summaryItems: [String]) {
        do {
            _ = try engine.addManualSession(
                projectId: projectId,
                startedAt: startedAt,
                endedAt: endedAt,
                note: note,
                summaryItems: summaryItems
            )
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateSession(
        sessionId: UUID,
        projectId: UUID?,
        startedAt: Date?,
        endedAt: Date?,
        note: String?,
        summaryItems: [String]?
    ) {
        do {
            _ = try engine.updateSession(
                sessionId: sessionId,
                projectId: projectId,
                startedAt: startedAt,
                endedAt: endedAt,
                note: note,
                summaryItems: summaryItems
            )
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteSession(sessionId: UUID) {
        do {
            try engine.deleteSession(sessionId: sessionId)
            lastErrorMessage = nil
            dataVersion &+= 1
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateSettings(_ newSettings: AutoControlSettings) {
        do {
            _ = try engine.updateSettings(newSettings)
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func runningRegularAppNames() -> [String] {
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .filter { !$0.isEmpty && $0 != "TaskTimer" }
        return Array(Set(names)).sorted()
    }
}
