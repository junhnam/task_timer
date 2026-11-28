import AppKit
import CoreGraphics
import Foundation
import IOKit

@MainActor
final class SystemActivityMonitor {
    private var tickTimer: Timer?
    private var activityToken: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var appActivateObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?
    private var screenUnlockObserver: NSObjectProtocol?

    func start(
        onTick: @escaping @MainActor (TimeInterval, String?, String?) -> Void,
        onSleep: @escaping @MainActor () -> Void,
        onWake: @escaping @MainActor () -> Void,
        onScreenLock: @escaping @MainActor () -> Void,
        onScreenUnlock: @escaping @MainActor () -> Void,
        onAppActivated: @escaping @MainActor (String?, String?) -> Void
    ) {
        stop()

        // Prevent macOS App Nap from throttling the 1-second idle-detection timer while allowing system sleep.
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "TaskTimer accurate idle timeout monitoring"
        )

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

        appActivateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleId = app?.bundleIdentifier
            let name = app?.localizedName
            Task { @MainActor in
                onAppActivated(bundleId, name)
            }
        }

        let distCenter = DistributedNotificationCenter.default()
        screenLockObserver = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in onScreenLock() }
        }

        screenUnlockObserver = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in onScreenUnlock() }
        }

        let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
            let idle = Self.currentOSIdleSeconds()
            Task { @MainActor in
                let front = NSWorkspace.shared.frontmostApplication
                onTick(idle, front?.localizedName, front?.bundleIdentifier)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.tickTimer = timer
    }

    func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
            self.activityToken = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver { wsCenter.removeObserver(sleepObserver) }
        if let screenSleepObserver { wsCenter.removeObserver(screenSleepObserver) }
        if let wakeObserver { wsCenter.removeObserver(wakeObserver) }
        if let appActivateObserver { wsCenter.removeObserver(appActivateObserver) }
        sleepObserver = nil
        screenSleepObserver = nil
        wakeObserver = nil
        appActivateObserver = nil

        let distCenter = DistributedNotificationCenter.default()
        if let screenLockObserver { distCenter.removeObserver(screenLockObserver) }
        if let screenUnlockObserver { distCenter.removeObserver(screenUnlockObserver) }
        screenLockObserver = nil
        screenUnlockObserver = nil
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
