import Foundation
import Observation
import TaskTimerCore
import TaskTimerServer

@MainActor
@Observable
final class AppViewModel {
    private(set) var snapshot: TimerStatusSnapshot
    private(set) var serverRunning: Bool = false
    private(set) var serverPort: UInt16 = TaskTimerConfig.serverPort
    private(set) var lastErrorMessage: String?

    private let engine: TimerEngine
    private let server: LocalHTTPServer
    private let activityMonitor = SystemActivityMonitor()
    private let notificationManager = NotificationManager()

    init() {
        let dbURL = TaskTimerConfig.defaultDatabaseURL()
        let store: SQLiteStore
        do {
            store = try SQLiteStore(databaseURL: dbURL)
        } catch {
            // Fallback to in-memory store if disk path fails unexpectedly
            store = try! SQLiteStore(inMemory: true)
            self.lastErrorMessage = "DB初期化エラー（一時モードで起動）: \(error.localizedDescription)"
        }

        let engine = TimerEngine(store: store)
        self.engine = engine
        self.server = LocalHTTPServer(engine: engine, port: TaskTimerConfig.serverPort)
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
                    self.refresh()
                case .resumeReminderTriggered(let offer):
                    self.notificationManager.sendResumeReminder(offer: offer)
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
            onTick: { [weak self] osIdle in
                guard let self else { return }
                try? self.engine.evaluateTick(osIdleSeconds: osIdle)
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

    // MARK: - Actions

    func createProject(name: String, colorHex: String? = nil, workspacePaths: [String] = [], keywords: [String] = []) {
        do {
            _ = try engine.createProject(name: name, colorHex: colorHex, workspacePaths: workspacePaths, keywords: keywords)
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateProject(id: UUID, name: String, colorHex: String, workspacePaths: [String], keywords: [String]) {
        do {
            _ = try engine.updateProject(
                id: id,
                name: name,
                colorHex: colorHex,
                workspacePaths: workspacePaths,
                keywords: keywords
            )
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteProject(id: UUID) {
        do {
            try engine.deleteProject(id: id)
            lastErrorMessage = nil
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
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func switchExclusive(to id: UUID) {
        do {
            _ = try engine.startProject(projectId: id, source: .manual, exclusive: true)
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stopProject(id: UUID) {
        do {
            _ = try engine.stopProject(projectId: id, reason: .manual)
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stopAll() {
        do {
            _ = try engine.stopAll(reason: .manual)
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func resumeFromOffer() {
        do {
            _ = try engine.resumeFromOffer()
            lastErrorMessage = nil
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func dismissResumeOffer() {
        engine.dismissResumeOffer()
        refresh()
    }
}
