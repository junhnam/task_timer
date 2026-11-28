import AppKit
import CoreGraphics
import Foundation
import IOKit

@MainActor
final class SystemActivityMonitor {
    private var tickTimer: Timer?
    private var sleepObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    func start(
        onTick: @escaping @MainActor (TimeInterval) -> Void,
        onSleep: @escaping @MainActor () -> Void,
        onWake: @escaping @MainActor () -> Void
    ) {
        stop()

        let wsCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in onSleep() }
        }

        screenSleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in onSleep() }
        }

        wakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in onWake() }
        }

        let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
            let idle = Self.currentOSIdleSeconds()
            Task { @MainActor in
                onTick(idle)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.tickTimer = timer
    }

    func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver { wsCenter.removeObserver(sleepObserver) }
        if let screenSleepObserver { wsCenter.removeObserver(screenSleepObserver) }
        if let wakeObserver { wsCenter.removeObserver(wakeObserver) }
        sleepObserver = nil
        screenSleepObserver = nil
        wakeObserver = nil
    }

    nonisolated static func currentOSIdleSeconds() -> TimeInterval {
        if let hidIdle = hidIdleSeconds() {
            return hidIdle
        }
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .keyDown, .flagsChanged, .scrollWheel
        ]
        var minSeconds = TimeInterval.greatestFiniteMagnitude
        for type in types {
            let s = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
            if !s.isNaN && !s.isInfinite && s >= 0 {
                minSeconds = min(minSeconds, s)
            }
        }
        return minSeconds == .greatestFiniteMagnitude ? 0 : minSeconds
    }

    nonisolated private static func hidIdleSeconds() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        if let num = prop as? NSNumber {
            return num.doubleValue / 1_000_000_000.0
        }
        return nil
    }
}
