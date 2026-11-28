import Foundation
import XCTest
@testable import TaskTimerCore
@testable import TaskTimerServer

private final class MockClock: TimerClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private final class TestHTTPBox: @unchecked Sendable {
    var data: Data?
    var err: Error?
}

final class TaskTimerTests: XCTestCase {
    private func makeEngine(
        idleTimeout: TimeInterval = 300,
        aiMaxSilence: TimeInterval = 600,
        settings: AutoControlSettings? = nil
    ) throws -> (TimerEngine, SQLiteStore, MockClock) {
        let store = try SQLiteStore(inMemory: true)
        let clock = MockClock()
        let engine = TimerEngine(
            store: store,
            clock: clock,
            idleTimeoutSeconds: idleTimeout,
            aiTurnMaxSilenceSeconds: aiMaxSilence,
            initialSettings: settings
        )
        return (engine, store, clock)
    }

    func testBasicStartAndStopAccumulatesSeconds() throws {
        let (engine, _, clock) = try makeEngine()
        let project = try engine.createProject(name: "AppDev")

        try engine.startProject(projectId: project.id, source: .manual)
        clock.advance(by: 65)
        try engine.stopProject(projectId: project.id)

        try engine.startProject(projectId: project.id, source: .manual)
        clock.advance(by: 35)
        try engine.stopProject(projectId: project.id)

        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.grandTotalSeconds, 100)
        XCTAssertEqual(snap.formattedGrandTotal, "00:01:40")
        XCTAssertEqual(snap.projects.first?.totalSeconds, 100)
    }

    func testConcurrentProjectsAccumulateIndependently() throws {
        let (engine, _, clock) = try makeEngine()
        let projA = try engine.createProject(name: "ProjectA")
        let projB = try engine.createProject(name: "ProjectB")

        try engine.startProject(projectId: projA.id, source: .manual, exclusive: false)
        try engine.startProject(projectId: projB.id, source: .manual, exclusive: false)

        clock.advance(by: 60)

        let runningSnap = try engine.statusSnapshot()
        XCTAssertEqual(runningSnap.activeSessions.count, 2)
        XCTAssertEqual(runningSnap.grandTotalSeconds, 120)
        XCTAssertEqual(runningSnap.formattedGrandTotal, "00:02:00")

        try engine.stopAll()

        let stoppedSnap = try engine.statusSnapshot()
        let map = Dictionary(uniqueKeysWithValues: stoppedSnap.projects.map { ($0.project.name, $0.totalSeconds) })
        XCTAssertEqual(map["ProjectA"], 60)
        XCTAssertEqual(map["ProjectB"], 60)
        XCTAssertEqual(stoppedSnap.grandTotalSeconds, 120)
    }

    func testExclusiveSwitchStopsOtherProjects() throws {
        let (engine, _, clock) = try makeEngine()
        let projA = try engine.createProject(name: "ProjectA")
        let projB = try engine.createProject(name: "ProjectB")

        try engine.startProject(projectId: projA.id, source: .manual)
        clock.advance(by: 45)
        try engine.startProject(projectId: projB.id, source: .manual, exclusive: true)
        clock.advance(by: 20)

        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 1)
        XCTAssertEqual(snap.activeSessions.first?.projectId, projB.id)
        let map = Dictionary(uniqueKeysWithValues: snap.projects.map { ($0.project.name, $0.totalSeconds) })
        XCTAssertEqual(map["ProjectA"], 45)
        XCTAssertEqual(map["ProjectB"], 20)
    }

    func testIdleAutoStopSubtractsIdleTime() throws {
        let (engine, _, clock) = try makeEngine(idleTimeout: 300)
        let proj = try engine.createProject(name: "Writing")

        try engine.startProject(projectId: proj.id, source: .manual)

        clock.advance(by: 120)
        try engine.evaluateTick(osIdleSeconds: 0)

        clock.advance(by: 299)
        try engine.evaluateTick(osIdleSeconds: 299)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 1)

        clock.advance(by: 1)
        try engine.evaluateTick(osIdleSeconds: 300)

        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.projects.first?.totalSeconds, 120)
        XCTAssertEqual(snap.resumeOffer?.stopReason, .idleTimeout)
        XCTAssertEqual(snap.resumeOffer?.projectIds, [proj.id])
    }

    func testConcurrentAISessionsStopIndependently() throws {
        let (engine, _, clock) = try makeEngine(idleTimeout: 300)
        let projA = try engine.createProject(name: "Music", keywords: ["suno"])
        let projB = try engine.createProject(name: "Coding", keywords: ["swift"])

        _ = try engine.handleAIActivity(conversationId: "conv-a", prompt: "suno composition", markTurnActive: true)
        _ = try engine.handleAIActivity(conversationId: "conv-b", prompt: "swift app", markTurnActive: true)

        clock.advance(by: 50)
        engine.handleAITurnEnd(conversationId: "conv-a")

        clock.advance(by: 200)
        _ = try engine.handleAIActivity(conversationId: "conv-b", markTurnActive: true)
        try engine.evaluateTick(osIdleSeconds: 0)

        clock.advance(by: 100)
        try engine.evaluateTick(osIdleSeconds: 0)

        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 1)
        XCTAssertEqual(snap.activeSessions.first?.projectId, projB.id)
        let map = Dictionary(uniqueKeysWithValues: snap.projects.map { ($0.project.name, $0.totalSeconds) })
        XCTAssertEqual(map["Music"], 50)
        XCTAssertEqual(map["Coding"], 350)
        _ = projA
    }

    func testAIWorkingKeepsCountingDespiteOSIdleAndFailsafe() throws {
        let (engine, _, clock) = try makeEngine(idleTimeout: 300, aiMaxSilence: 600)
        _ = try engine.createProject(name: "AutoBuild", keywords: ["build"])

        _ = try engine.handleAIActivity(conversationId: "conv-1", prompt: "run build", markTurnActive: true)

        clock.advance(by: 200)
        _ = try engine.handleAIActivity(conversationId: "conv-1", markTurnActive: true)
        try engine.evaluateTick(osIdleSeconds: 200)

        clock.advance(by: 200)
        _ = try engine.handleAIActivity(conversationId: "conv-1", markTurnActive: true)
        try engine.evaluateTick(osIdleSeconds: 400)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 1)

        clock.advance(by: 600)
        try engine.evaluateTick(osIdleSeconds: 1000)

        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.projects.first?.totalSeconds, 400)
    }

    func testSleepStopsAllAndResumeReminderFiresOnceInConfirmMode() throws {
        let confirmSettings = AutoControlSettings(idleTimeoutSeconds: 300, autoResumeOnReturn: false)
        let (engine, _, clock) = try makeEngine(idleTimeout: 300, settings: confirmSettings)
        let projA = try engine.createProject(name: "Alpha")
        let projB = try engine.createProject(name: "Beta")

        final class EventCapture: @unchecked Sendable {
            var reminders: [ResumeOffer] = []
        }
        let capture = EventCapture()
        engine.setEventHandler { event in
            if case .resumeReminderTriggered(let offer) = event {
                capture.reminders.append(offer)
            }
        }

        try engine.startProject(projectId: projA.id, source: .manual)
        try engine.startProject(projectId: projB.id, source: .manual)
        clock.advance(by: 90)

        try engine.handleSleep()
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)
        XCTAssertEqual(capture.reminders.count, 0)

        clock.advance(by: 600)
        engine.handleWake()
        try engine.evaluateTick(osIdleSeconds: 0)
        XCTAssertEqual(capture.reminders.count, 1)
        XCTAssertEqual(Set(capture.reminders[0].projectIds), Set([projA.id, projB.id]))

        clock.advance(by: 1)
        try engine.evaluateTick(osIdleSeconds: 0)
        XCTAssertEqual(capture.reminders.count, 1)

        let resumed = try engine.resumeFromOffer()
        XCTAssertEqual(resumed.count, 2)
        let afterResume = try engine.statusSnapshot()
        XCTAssertEqual(afterResume.activeSessions.count, 2)
        XCTAssertNil(afterResume.resumeOffer)
    }

    func testAutoResumeOnReturnWithinWindowAndUndo() throws {
        let settings = AutoControlSettings(idleTimeoutSeconds: 300, autoResumeOnReturn: true, autoResumeMaxGapSeconds: 3600)
        let (engine, _, clock) = try makeEngine(idleTimeout: 300, settings: settings)
        let proj = try engine.createProject(name: "DeepWork")

        final class EventCapture: @unchecked Sendable {
            var autoResumed: [AutoResumeNotificationInfo] = []
        }
        let capture = EventCapture()
        engine.setEventHandler { event in
            if case .autoResumed(let info) = event {
                capture.autoResumed.append(info)
            }
        }

        try engine.startProject(projectId: proj.id, source: .manual)
        clock.advance(by: 120)
        try engine.handleScreenLock()
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)
        XCTAssertEqual(try engine.statusSnapshot().resumeOffer?.stopReason, .screenLock)

        // Return 10 minutes later (within 60m window) -> automatically resumes
        clock.advance(by: 600)
        engine.handleScreenUnlock()
        try engine.evaluateTick(osIdleSeconds: 0)

        XCTAssertEqual(capture.autoResumed.count, 1)
        XCTAssertEqual(capture.autoResumed[0].projectIds, [proj.id])
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 1)
        XCTAssertNil(try engine.statusSnapshot().resumeOffer)

        // Undo auto-resume discards the auto-resumed session cleanly
        clock.advance(by: 5)
        try engine.undoAutoResume(projectIds: [proj.id])
        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.projects.first?.totalSeconds, 120)
    }

    func testAutoResumeFallsBackToReminderWhenGapExceeded() throws {
        let settings = AutoControlSettings(idleTimeoutSeconds: 300, autoResumeOnReturn: true, autoResumeMaxGapSeconds: 1800)
        let (engine, _, clock) = try makeEngine(idleTimeout: 300, settings: settings)
        let proj = try engine.createProject(name: "Focus")

        final class EventCapture: @unchecked Sendable {
            var reminders: [ResumeOffer] = []
            var autoResumed: [AutoResumeNotificationInfo] = []
        }
        let capture = EventCapture()
        engine.setEventHandler { event in
            switch event {
            case .resumeReminderTriggered(let o): capture.reminders.append(o)
            case .autoResumed(let i): capture.autoResumed.append(i)
            case .stateChanged, .sessionCompleted: break
            }
        }

        try engine.startProject(projectId: proj.id, source: .manual)
        clock.advance(by: 60)
        try engine.handleSleep()

        // Return 40 minutes later (> 30m max gap) -> remind only, do not auto-start
        clock.advance(by: 2400)
        engine.handleWake()
        try engine.evaluateTick(osIdleSeconds: 0)

        XCTAssertEqual(capture.autoResumed.count, 0)
        XCTAssertEqual(capture.reminders.count, 1)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)
    }

    func testAssociatedAppActivationAutoResumesProject() throws {
        let (engine, _, _) = try makeEngine()
        let music = try engine.createProject(name: "ClaudeMusic", associatedApps: ["Logic Pro"])

        final class EventCapture: @unchecked Sendable {
            var autoResumed: [AutoResumeNotificationInfo] = []
        }
        let capture = EventCapture()
        engine.setEventHandler { event in
            if case .autoResumed(let info) = event {
                capture.autoResumed.append(info)
            }
        }

        // Unrelated app does nothing
        let none = try engine.handleAppActivated(bundleIdentifier: "com.apple.Safari", appName: "Safari")
        XCTAssertTrue(none.isEmpty)

        // Associated app starts project automatically
        let started = try engine.handleAppActivated(bundleIdentifier: "com.apple.logic10", appName: "Logic Pro")
        XCTAssertEqual(started.map(\.id), [music.id])
        XCTAssertEqual(capture.autoResumed.count, 1)
        XCTAssertEqual(capture.autoResumed[0].triggerSource, .appSwitch)

        // Activating again while already running does not duplicate
        let second = try engine.handleAppActivated(bundleIdentifier: "com.apple.logic10", appName: "Logic Pro")
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(capture.autoResumed.count, 1)
    }

    func testDBRestoresAIConversationMappingAcrossRestart() throws {
        let store = try SQLiteStore(inMemory: true)
        let clock = MockClock()
        let engine1 = TimerEngine(store: store, clock: clock)
        let proj = try engine1.createProject(name: "task_timer", workspacePaths: ["/tmp/demo/task_timer"])

        _ = try engine1.handleAISessionStart(conversationId: "conv-persist", cwd: "/tmp/demo/task_timer")
        clock.advance(by: 30)
        try engine1.stopAll()

        // Simulate app restart with fresh TimerEngine instance (empty in-memory map)
        let engine2 = TimerEngine(store: store, clock: clock)
        let outcome = try engine2.handleAIActivity(
            conversationId: "conv-persist",
            cwd: "/tmp",
            prompt: "Phase 2 を進めてください",
            markTurnActive: true
        )
        XCTAssertTrue(outcome.started)
        XCTAssertFalse(outcome.isPending)
        XCTAssertEqual(outcome.matchedProjectId, proj.id)
    }

    func testManualStartSuppressesPendingResumeReminder() throws {
        let (engine, _, clock) = try makeEngine(idleTimeout: 300)
        let projA = try engine.createProject(name: "Alpha")
        let projB = try engine.createProject(name: "Beta")

        final class EventCapture: @unchecked Sendable {
            var reminders: [ResumeOffer] = []
        }
        let capture = EventCapture()
        engine.setEventHandler { event in
            if case .resumeReminderTriggered(let offer) = event {
                capture.reminders.append(offer)
            }
        }

        try engine.startProject(projectId: projA.id, source: .manual)
        clock.advance(by: 300)
        try engine.evaluateTick(osIdleSeconds: 300)

        try engine.startProject(projectId: projB.id, source: .manual)
        clock.advance(by: 1)
        try engine.evaluateTick(osIdleSeconds: 0)

        XCTAssertEqual(capture.reminders.count, 0)
        XCTAssertNil(try engine.statusSnapshot().resumeOffer)
    }

    func testAIContextMatchingAndPendingSessionPromotion() throws {
        let (engine, _, clock) = try makeEngine()
        let existing = try engine.createProject(
            name: "MusicStudio",
            workspacePaths: ["/tmp/demo/music_studio"],
            keywords: ["suno", "作曲"]
        )

        let startOutcome = try engine.handleAISessionStart(
            conversationId: "c-path",
            cwd: "/tmp/demo/music_studio/tracks"
        )
        XCTAssertTrue(startOutcome.started)
        XCTAssertEqual(startOutcome.matchedProjectId, existing.id)

        let pendingOutcome = try engine.handleAIActivity(
            conversationId: "c-new",
            cwd: "/tmp",
            prompt: "新しいツールを作りたい",
            markTurnActive: true
        )
        XCTAssertTrue(pendingOutcome.started)
        XCTAssertTrue(pendingOutcome.isPending)

        clock.advance(by: 25)

        let resolved = try engine.resolveAIConversation(
            conversationId: "c-new",
            projectName: "NewUtility",
            workspacePath: "/tmp/new_utility",
            keywords: ["utility"],
            createIfMissing: true
        )
        XCTAssertTrue(resolved.created)
        XCTAssertEqual(resolved.project.name, "NewUtility")

        clock.advance(by: 15)
        try engine.stopProject(projectId: resolved.project.id)

        let snap = try engine.statusSnapshot()
        let newUtility = snap.projects.first(where: { $0.project.name == "NewUtility" })
        XCTAssertEqual(newUtility?.totalSeconds, 40)
    }

    func testCrashRecoveryClosesUnclosedSessionsAtLastHeartbeat() throws {
        let store = try SQLiteStore(inMemory: true)
        let clock = MockClock()
        let engine1 = TimerEngine(store: store, clock: clock, checkpointIntervalSeconds: 30)
        let proj = try engine1.createProject(name: "CrashTest")

        try engine1.startProject(projectId: proj.id, source: .manual)
        clock.advance(by: 45)
        try engine1.evaluateTick(osIdleSeconds: 0)

        clock.advance(by: 1000)
        let engine2 = TimerEngine(store: store, clock: clock)
        let recovered = try engine2.recoverUnclosedSessions()
        XCTAssertEqual(recovered, 1)

        let snap = try engine2.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.projects.first?.totalSeconds, 45)
    }

    func testMidnightCrossingSessionSplitsAccuratelyAcrossDays() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let day1 = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 23, minute: 50, second: 0))!
        let day2End = cal.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 0, minute: 20, second: 0))!

        let store = try SQLiteStore(inMemory: true)
        let clock = MockClock(day2End)
        let engine = TimerEngine(store: store, clock: clock)
        let proj = try engine.createProject(name: "NightOwl")

        _ = try engine.addManualSession(projectId: proj.id, startedAt: day1, endedAt: day2End, note: "late night coding")

        let report = try engine.logsReport(from: day1, toInclusive: day2End, calendar: cal)
        XCTAssertEqual(report.totalSeconds, 1800)
        XCTAssertEqual(report.activeDays, 2)
        XCTAssertEqual(report.dailySummaries.count, 2)
        XCTAssertEqual(report.dailySummaries[0].dateKey, "2026-11-28")
        XCTAssertEqual(report.dailySummaries[0].totalSeconds, 600)
        XCTAssertEqual(report.dailySummaries[1].dateKey, "2026-11-29")
        XCTAssertEqual(report.dailySummaries[1].totalSeconds, 1200)
    }

    func testSessionManualAddUpdateAndDeleteReflectsInLogsAndTotals() throws {
        let (engine, _, clock) = try makeEngine()
        let projA = try engine.createProject(name: "ProjA")
        let projB = try engine.createProject(name: "ProjB")

        let t0 = clock.now
        let t1 = t0.addingTimeInterval(600)
        let session = try engine.addManualSession(projectId: projA.id, startedAt: t0, endedAt: t1, note: "initial")
        XCTAssertEqual(try engine.statusSnapshot().grandTotalSeconds, 600)

        // Reassign to ProjB and adjust duration to 900s
        _ = try engine.updateSession(
            sessionId: session.id,
            projectId: projB.id,
            startedAt: t0,
            endedAt: t0.addingTimeInterval(900),
            note: "updated"
        )
        let snapAfterUpdate = try engine.statusSnapshot()
        let map = Dictionary(uniqueKeysWithValues: snapAfterUpdate.projects.map { ($0.project.name, $0.totalSeconds) })
        XCTAssertEqual(map["ProjA"], 0)
        XCTAssertEqual(map["ProjB"], 900)

        // Delete session
        try engine.deleteSession(sessionId: session.id)
        XCTAssertEqual(try engine.statusSnapshot().grandTotalSeconds, 0)
        let report = try engine.logsReport(from: t0, toInclusive: t0)
        XCTAssertEqual(report.sessions.count, 0)
    }

    func testLocalHTTPServerEndToEndIncludingPhase2LogsAndSettings() throws {
        let (engine, _, clock) = try makeEngine()
        let server = LocalHTTPServer(engine: engine, port: 0, authToken: "test-secret-token")
        try server.start()
        defer { server.stop() }

        let port = server.actualPort
        XCTAssertGreaterThan(port, 0)

        func send<B: Encodable, R: Decodable>(_ method: String, _ path: String, body: B?, as type: R.Type) throws -> R {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            req.httpMethod = method
            req.setValue("Bearer \(server.apiToken)", forHTTPHeaderField: "Authorization")
            if let body {
                req.httpBody = try TaskTimerJSON.makeEncoder().encode(body)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let sem = DispatchSemaphore(value: 0)
            let box = TestHTTPBox()
            URLSession.shared.dataTask(with: req) { data, _, err in
                box.data = data; box.err = err; sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 5)
            if let err = box.err { throw err }
            return try TaskTimerJSON.makeDecoder().decode(R.self, from: box.data!)
        }

        let health = try send("GET", "/api/v1/health", body: Optional<Int>.none, as: HealthResponse.self)
        XCTAssertTrue(health.ok)

        let startRes = try send(
            "POST",
            "/api/v1/timer/start",
            body: StartTimerRequest(projectName: "APIProject", createIfMissing: true),
            as: StartTimerResponse.self
        )
        XCTAssertTrue(startRes.created)

        clock.advance(by: 30)

        let aiRes = try send(
            "POST",
            "/api/v1/ai/resolve",
            body: AIResolveRequest(conversationId: "http-conv", projectName: "AIParallel", createIfMissing: true),
            as: StartTimerResponse.self
        )
        XCTAssertEqual(aiRes.status.activeSessions.count, 2)

        clock.advance(by: 30)

        let stopRes = try send("POST", "/api/v1/timer/stop", body: StopTimerRequest(all: true), as: StopTimerResponse.self)
        XCTAssertEqual(stopRes.stoppedCount, 2)
        XCTAssertEqual(stopRes.status.grandTotalSeconds, 90)

        // Phase 2: Query logs via HTTP
        let dayKey = LogAnalytics.dateKey(for: clock.now)
        let logs = try send("GET", "/api/v1/logs?from=\(dayKey)&to=\(dayKey)", body: Optional<Int>.none, as: LogsReport.self)
        XCTAssertEqual(logs.totalSeconds, 90)
        XCTAssertEqual(logs.sessions.count, 2)

        // Phase 2: Manual session add & delete via HTTP
        let manual = try send(
            "POST",
            "/api/v1/sessions",
            body: CreateSessionRequest(
                projectId: startRes.project.id,
                startedAt: clock.now.addingTimeInterval(-120),
                endedAt: clock.now,
                note: "http manual"
            ),
            as: TimeSession.self
        )
        XCTAssertEqual(manual.durationSeconds, 120)

        let del = try send("DELETE", "/api/v1/sessions/\(manual.id.uuidString)", body: Optional<Int>.none, as: SimpleOKResponse.self)
        XCTAssertTrue(del.ok)

        // Phase 2: Update settings via HTTP
        let updatedSettings = try send(
            "PATCH",
            "/api/v1/settings",
            body: AutoControlSettings(idleTimeoutSeconds: 600, stopOnSleepAndLock: true, autoResumeOnReturn: false, autoResumeMaxGapSeconds: 1800, autoResumeOnAppSwitch: true),
            as: AutoControlSettings.self
        )
        XCTAssertEqual(updatedSettings.idleTimeoutSeconds, 600)
        XCTAssertFalse(updatedSettings.autoResumeOnReturn)
    }

    func testSoloAISessionAutoStopsEvenWhileUserUsesOtherApps() throws {
        let (engine, _, clock) = try makeEngine(idleTimeout: 300)
        let proj = try engine.createProject(name: "SoloAI", keywords: ["solo"])

        final class EventCapture: @unchecked Sendable {
            var autoResumedCount = 0
        }
        let capture = EventCapture()
        engine.setEventHandler { event in
            if case .autoResumed = event {
                capture.autoResumedCount += 1
            }
        }

        _ = try engine.handleAIActivity(conversationId: "conv-solo", prompt: "solo task implementation", markTurnActive: true)
        clock.advance(by: 80)
        engine.handleAITurnEnd(conversationId: "conv-solo")

        // User keeps actively using an unrelated app (Safari, osIdle = 0) for 5 minutes
        clock.advance(by: 299)
        try engine.evaluateTick(osIdleSeconds: 0, frontmostAppName: "Safari", frontmostBundleId: "com.apple.Safari")
        let snapBefore = try engine.statusSnapshot()
        XCTAssertEqual(snapBefore.activeSessions.count, 1)
        XCTAssertEqual(snapBefore.activeSessions.first?.secondsUntilIdleStop, 1)

        // At 300s after AI turn end, AI session MUST auto-stop at t=80s even though osIdle == 0
        clock.advance(by: 1)
        try engine.evaluateTick(osIdleSeconds: 0, frontmostAppName: "Safari", frontmostBundleId: "com.apple.Safari")

        let snapAfter = try engine.statusSnapshot()
        XCTAssertEqual(snapAfter.activeSessions.count, 0)
        XCTAssertEqual(snapAfter.projects.first(where: { $0.id == proj.id })?.totalSeconds, 80)

        // Next tick while still in Safari must NOT immediately auto-resume into an infinite loop
        clock.advance(by: 1)
        try engine.evaluateTick(osIdleSeconds: 0, frontmostAppName: "Safari", frontmostBundleId: "com.apple.Safari")
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)
        XCTAssertEqual(capture.autoResumedCount, 0)
    }

    func testTaskSummaryAutoExtractionFromGitAndPRAndDailyAggregation() throws {
        XCTAssertEqual(
            LogAnalytics.extractTaskSummary(fromCommand: "gh pr create --title \"Add date-based log summaries\" --body \"...\""),
            "PR: Add date-based log summaries"
        )
        XCTAssertEqual(
            LogAnalytics.extractTaskSummary(fromCommand: "git commit -m \"feat: add summary bullets\""),
            "Commit: feat: add summary bullets"
        )
        XCTAssertNil(LogAnalytics.extractTaskSummary(fromPrompt: "pushして"))
        XCTAssertEqual(
            LogAnalytics.extractTaskSummary(fromPrompt: "日時ログに対してタスク内容を箇条書きでサマリできるようにして"),
            "日時ログに対してタスク内容を箇条書きでサマリできるようにして"
        )

        let (engine, _, clock) = try makeEngine()
        _ = try engine.createProject(name: "SummaryProj", keywords: ["summary"])

        _ = try engine.handleAIActivity(
            conversationId: "conv-sum",
            prompt: "日時ログのサマリ機能をsummaryプロジェクトに実装して",
            markTurnActive: true
        )
        _ = try engine.handleAIActivity(
            conversationId: "conv-sum",
            markTurnActive: true,
            summaryItems: ["Commit: feat: add summary bullets", "PR: Add date-based log summaries"]
        )
        _ = try engine.appendSummaryItems(
            projectName: "SummaryProj",
            items: ["・PR: Add date-based log summaries", "- 手動追記した完了事項"]
        )

        clock.advance(by: 60)
        try engine.stopAll()

        let report = try engine.logsReport(from: clock.now, toInclusive: clock.now)
        XCTAssertEqual(report.taskSummaries.count, 1)
        let items = report.taskSummaries[0].items
        XCTAssertTrue(items.contains("日時ログのサマリ機能をsummaryプロジェクトに実装して"))
        XCTAssertTrue(items.contains("Commit: feat: add summary bullets"))
        XCTAssertTrue(items.contains("PR: Add date-based log summaries"))
        XCTAssertTrue(items.contains("手動追記した完了事項"))
        // Duplicates must be deduplicated
        XCTAssertEqual(items.filter { $0 == "PR: Add date-based log summaries" }.count, 1)
    }

    func testAITriggeredSessionDoesNotAutoResumeOnGenericPCActivity() throws {
        let settings = AutoControlSettings(idleTimeoutSeconds: 300, autoResumeOnReturn: true, autoResumeMaxGapSeconds: 3600)
        let (engine, _, clock) = try makeEngine(idleTimeout: 300, settings: settings)
        let oldProj = try engine.createProject(name: "task_timer", keywords: ["task_timer"])

        // 1. AI runs oldProj, finishes turn, user walks away for 20 minutes -> idle_timeout stops oldProj
        _ = try engine.handleAIActivity(conversationId: "conv-old", prompt: "task_timer implementation", markTurnActive: true)
        clock.advance(by: 120)
        engine.handleAITurnEnd(conversationId: "conv-old")

        clock.advance(by: 300)
        try engine.evaluateTick(osIdleSeconds: 300)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)

        // 2. User returns to Mac and moves mouse/keyboard (osIdle = 0)
        // Because oldProj was AI-triggered, generic PC activity must NOT auto-resume oldProj!
        clock.advance(by: 1200)
        try engine.evaluateTick(osIdleSeconds: 0)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)

        // 3. User starts a DIFFERENT AI task ("github-security-audit") -> ONLY the new project runs
        _ = try engine.resolveAIConversation(
            conversationId: "conv-sec",
            projectName: "github-security-audit",
            createIfMissing: true
        )
        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 1)
        XCTAssertEqual(snap.activeSessions.first?.projectName, "github-security-audit")
        XCTAssertEqual(snap.projects.first(where: { $0.id == oldProj.id })?.isRunning, false)
    }

    func testGenericParentDirectoryIsNeverRegisteredAsWorkspacePath() throws {
        let (engine, _, _) = try makeEngine()
        let home = ProjectMatcher.normalizePath(NSHomeDirectory())
        let docsDir = "\(home)/Documents"

        // Child project registered under a custom parent directory
        _ = try engine.createProject(name: "ChildApp", workspacePaths: ["/tmp/workroot/child_app"])

        // Resolving a new project with ~/Documents or a non-git parent directory must NOT store that broad container path
        let res1 = try engine.resolveAIConversation(
            conversationId: "conv-g1",
            projectName: "SecurityAudit",
            workspacePath: docsDir,
            createIfMissing: true
        )
        XCTAssertTrue(res1.project.workspacePaths.isEmpty)

        let res2 = try engine.resolveAIConversation(
            conversationId: "conv-g2",
            projectName: "ParentAttempt",
            workspacePath: "/tmp/workroot",
            createIfMissing: true
        )
        XCTAssertTrue(res2.project.workspacePaths.isEmpty)
    }

    func testSyncSettingsShorthandURLResolution() {
        XCTAssertEqual(
            SyncSettings(enabled: true, remoteURL: "example/task-timer-data").resolvedRemoteURL,
            "https://github.com/example/task-timer-data.git"
        )
        XCTAssertEqual(
            SyncSettings(enabled: true, remoteURL: "https://github.com/example/repo.git").resolvedRemoteURL,
            "https://github.com/example/repo.git"
        )
        XCTAssertEqual(
            SyncSettings(enabled: true, remoteURL: "/tmp/local-bare.git").resolvedRemoteURL,
            "/tmp/local-bare.git"
        )
    }

    func testGitRepoBidirectionalSyncMergeRestoreAndTombstones() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("task_timer_git_sync_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        // Create a real local bare git repository acting as the private GitHub remote
        let bareURL = tmpRoot.appendingPathComponent("remote.git", isDirectory: true)
        let initProc = Process()
        initProc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        initProc.arguments = ["init", "--bare", "-b", "main", bareURL.path]
        try initProc.run()
        initProc.waitUntilExit()
        XCTAssertEqual(initProc.terminationStatus, 0)

        // Device A setup
        let storeA = try SQLiteStore(databaseURL: tmpRoot.appendingPathComponent("macA/task_timer.sqlite"))
        let engineA = TimerEngine(store: storeA)
        let syncA = SyncManager(
            store: storeA,
            transport: LocalGitRepoTransport(workingDirectory: tmpRoot.appendingPathComponent("macA/sync-repo"))
        )
        _ = try syncA.updateSettings(SyncSettings(enabled: true, remoteURL: bareURL.path))

        let alpha = try engineA.createProject(name: "Alpha")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let octStart = cal.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 10, minute: 0))!
        let novStart = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 10, minute: 0))!
        let sOct = try engineA.addManualSession(projectId: alpha.id, startedAt: octStart, endedAt: octStart.addingTimeInterval(600), summaryItems: ["Oct milestone"])
        _ = try engineA.addManualSession(projectId: alpha.id, startedAt: novStart, endedAt: novStart.addingTimeInterval(900), summaryItems: ["Nov milestone"])

        let resA1 = try syncA.syncNow()
        XCTAssertTrue(resA1.pushedToRemote)
        XCTAssertEqual(resA1.monthsSynced, 2)

        // Device B (fresh Mac restoration)
        let storeB = try SQLiteStore(databaseURL: tmpRoot.appendingPathComponent("macB/task_timer.sqlite"))
        let engineB = TimerEngine(store: storeB)
        let syncB = SyncManager(
            store: storeB,
            transport: LocalGitRepoTransport(workingDirectory: tmpRoot.appendingPathComponent("macB/sync-repo"))
        )
        _ = try syncB.updateSettings(SyncSettings(enabled: true, remoteURL: bareURL.path))

        let resB1 = try syncB.syncNow()
        XCTAssertEqual(resB1.projectsPulled, 1)
        XCTAssertEqual(resB1.sessionsPulled, 2)
        XCTAssertEqual(try engineB.statusSnapshot().grandTotalSeconds, 1500)

        // Concurrent edits on both devices + deletion on Device B
        _ = try engineA.addManualSession(projectId: alpha.id, startedAt: novStart.addingTimeInterval(3600), endedAt: novStart.addingTimeInterval(3900), summaryItems: ["From Mac A"])
        let beta = try engineB.createProject(name: "Beta")
        _ = try engineB.addManualSession(projectId: beta.id, startedAt: novStart.addingTimeInterval(7200), endedAt: novStart.addingTimeInterval(7400), summaryItems: ["From Mac B"])
        try engineB.deleteSession(sessionId: sOct.id)

        // Bidirectional sync without conflict
        _ = try syncB.syncNow()
        _ = try syncA.syncNow()
        _ = try syncB.syncNow()

        // Both devices must converge to identical totals (900 + 300 + 200 = 1400s; deleted 600s stays deleted!)
        let snapA = try engineA.statusSnapshot()
        let snapB = try engineB.statusSnapshot()
        XCTAssertEqual(snapA.projects.count, 2)
        XCTAssertEqual(snapB.projects.count, 2)
        XCTAssertEqual(snapA.grandTotalSeconds, 1400)
        XCTAssertEqual(snapB.grandTotalSeconds, 1400)
    }

    func testLocalHTTPServerSecurityRejectsUnauthorizedCSRFAndOversizedDateRange() throws {
        let (engine, _, _) = try makeEngine()
        let server = LocalHTTPServer(engine: engine, port: 0, authToken: "sec-token-123")
        try server.start()
        defer { server.stop() }

        let port = server.actualPort

        func statusCode(for req: URLRequest) throws -> Int {
            let sem = DispatchSemaphore(value: 0)
            final class StatusBox: @unchecked Sendable {
                var code: Int = 0
                var err: Error?
            }
            let box = StatusBox()
            URLSession.shared.dataTask(with: req) { _, resp, err in
                box.code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                box.err = err
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 5)
            if let err = box.err { throw err }
            return box.code
        }

        // 1. Missing Authorization -> 401
        let unauthReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/status")!)
        XCTAssertEqual(try statusCode(for: unauthReq), 401)

        // 2. Wrong Authorization -> 401
        var wrongAuth = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/status")!)
        wrongAuth.setValue("Bearer wrong-token", forHTTPHeaderField: "Authorization")
        XCTAssertEqual(try statusCode(for: wrongAuth), 401)

        // 3. Cross-origin Origin header -> 403
        var csrfReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/projects")!)
        csrfReq.httpMethod = "POST"
        csrfReq.setValue("Bearer sec-token-123", forHTTPHeaderField: "Authorization")
        csrfReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        csrfReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        csrfReq.httpBody = Data("{\"name\":\"Injected\"}".utf8)
        XCTAssertEqual(try statusCode(for: csrfReq), 403)

        // 4. Non-JSON Content-Type on POST -> 415
        var textReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/projects")!)
        textReq.httpMethod = "POST"
        textReq.setValue("Bearer sec-token-123", forHTTPHeaderField: "Authorization")
        textReq.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        textReq.httpBody = Data("{\"name\":\"PlainCSRF\"}".utf8)
        XCTAssertEqual(try statusCode(for: textReq), 415)

        // 5. Oversized date range on /api/v1/logs -> 400
        var hugeRange = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/logs?from=2020-01-01&to=2026-11-28")!)
        hugeRange.setValue("Bearer sec-token-123", forHTTPHeaderField: "Authorization")
        XCTAssertEqual(try statusCode(for: hugeRange), 400)
    }
}
