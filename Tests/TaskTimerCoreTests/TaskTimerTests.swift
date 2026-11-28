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
        aiMaxSilence: TimeInterval = 600
    ) throws -> (TimerEngine, SQLiteStore, MockClock) {
        let store = try SQLiteStore(inMemory: true)
        let clock = MockClock()
        let engine = TimerEngine(
            store: store,
            clock: clock,
            idleTimeoutSeconds: idleTimeout,
            aiTurnMaxSilenceSeconds: aiMaxSilence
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

        // Active user input up to t=120s
        clock.advance(by: 120)
        try engine.evaluateTick(osIdleSeconds: 0)

        // User stops touching keyboard/mouse; at 299s idle timer must still run
        clock.advance(by: 299)
        try engine.evaluateTick(osIdleSeconds: 299)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 1)

        // At 300s idle, timer auto-stops and subtracts the 300s idle period -> 120s recorded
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
        // Conv A finishes its turn at t=50; Conv B keeps receiving tool heartbeats
        engine.handleAITurnEnd(conversationId: "conv-a")

        clock.advance(by: 200)
        _ = try engine.handleAIActivity(conversationId: "conv-b", markTurnActive: true)
        try engine.evaluateTick(osIdleSeconds: 0) // User is actively typing (for B or other work)

        // At t=350 (300s since A's last AI activity), A stops independently at t=50 while B continues!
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

        // User is completely away (osIdle = 400s > 300s), but AI sends heartbeat at t=200 and t=400
        clock.advance(by: 200)
        _ = try engine.handleAIActivity(conversationId: "conv-1", markTurnActive: true)
        try engine.evaluateTick(osIdleSeconds: 200)

        clock.advance(by: 200)
        _ = try engine.handleAIActivity(conversationId: "conv-1", markTurnActive: true)
        try engine.evaluateTick(osIdleSeconds: 400)
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 1)

        // Now simulate AI crash (no Stop hook, no heartbeats for 600s) -> failsafe stops at t=400
        clock.advance(by: 600)
        try engine.evaluateTick(osIdleSeconds: 1000)

        let snap = try engine.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.projects.first?.totalSeconds, 400)
    }

    func testSleepStopsAllAndResumeReminderFiresOnceOnUserReturn() throws {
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
        try engine.startProject(projectId: projB.id, source: .manual)
        clock.advance(by: 90)

        try engine.handleSleep()
        XCTAssertEqual(try engine.statusSnapshot().activeSessions.count, 0)
        XCTAssertEqual(capture.reminders.count, 0)

        // Wake up and user starts interacting (osIdle = 0)
        clock.advance(by: 600)
        engine.handleWake()
        try engine.evaluateTick(osIdleSeconds: 0)
        XCTAssertEqual(capture.reminders.count, 1)
        XCTAssertEqual(Set(capture.reminders[0].projectIds), Set([projA.id, projB.id]))

        // Subsequent ticks must not spam reminder again
        clock.advance(by: 1)
        try engine.evaluateTick(osIdleSeconds: 0)
        XCTAssertEqual(capture.reminders.count, 1)

        // Resuming from offer restarts both projects
        let resumed = try engine.resumeFromOffer()
        XCTAssertEqual(resumed.count, 2)
        let afterResume = try engine.statusSnapshot()
        XCTAssertEqual(afterResume.activeSessions.count, 2)
        XCTAssertNil(afterResume.resumeOffer)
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
        try engine.evaluateTick(osIdleSeconds: 300) // auto-stopped

        // User manually starts another project before idle return tick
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

        // 1. Subpath match (including NFD/NFC normalization)
        let startOutcome = try engine.handleAISessionStart(
            conversationId: "c-path",
            cwd: "/tmp/demo/music_studio/tracks"
        )
        XCTAssertTrue(startOutcome.started)
        XCTAssertEqual(startOutcome.matchedProjectId, existing.id)

        // 2. Unknown prompt in generic folder starts a pending session, then AI resolves it to a new project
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

        // Elapsed time from pending start (25s) + post-resolution (15s) = 40s preserved without loss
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
        try engine1.evaluateTick(osIdleSeconds: 0) // persists checkpoint at t=45

        // Simulate abrupt crash without stop(); launch a fresh engine instance on the same store
        clock.advance(by: 1000)
        let engine2 = TimerEngine(store: store, clock: clock)
        let recovered = try engine2.recoverUnclosedSessions()
        XCTAssertEqual(recovered, 1)

        let snap = try engine2.statusSnapshot()
        XCTAssertEqual(snap.activeSessions.count, 0)
        XCTAssertEqual(snap.projects.first?.totalSeconds, 45)
    }

    func testLocalHTTPServerEndToEnd() throws {
        let (engine, _, clock) = try makeEngine()
        let server = LocalHTTPServer(engine: engine, port: 0)
        try server.start()
        defer { server.stop() }

        let port = server.actualPort
        XCTAssertGreaterThan(port, 0)

        func send<B: Encodable, R: Decodable>(_ method: String, _ path: String, body: B?, as type: R.Type) throws -> R {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            req.httpMethod = method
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
        XCTAssertEqual(startRes.project.name, "APIProject")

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
        XCTAssertEqual(stopRes.status.grandTotalSeconds, 90) // 60s + 30s
    }
}
