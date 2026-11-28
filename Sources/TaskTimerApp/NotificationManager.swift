import Foundation
import TaskTimerCore
import UserNotifications

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private static let categoryId = "TASK_TIMER_RESUME_CATEGORY"
    private static let resumeActionId = "TASK_TIMER_RESUME_ACTION"
    private static let dismissActionId = "TASK_TIMER_DISMISS_ACTION"

    private let isAvailable: Bool
    private var onResume: (@Sendable () -> Void)?
    private var onDismiss: (@Sendable () -> Void)?

    override init() {
        let bundleURL = Bundle.main.bundleURL
        let hasBundleId = Bundle.main.bundleIdentifier != nil
        self.isAvailable = (bundleURL.pathExtension == "app" && hasBundleId)
        super.init()
    }

    func configure(
        onResume: @escaping @Sendable () -> Void,
        onDismiss: @escaping @Sendable () -> Void
    ) {
        self.onResume = onResume
        self.onDismiss = onDismiss
        guard isAvailable else { return }

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let resumeAction = UNNotificationAction(
            identifier: Self.resumeActionId,
            title: "再開する",
            options: []
        )
        let dismissAction = UNNotificationAction(
            identifier: Self.dismissActionId,
            title: "閉じる",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryId,
            actions: [resumeAction, dismissAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func sendResumeReminder(offer: ResumeOffer) {
        guard isAvailable else { return }

        let content = UNMutableNotificationContent()
        content.title = "タイマーを再開しますか？"
        let reasonText = offer.stopReason == .sleep ? "スリープにより自動停止" : "5分無操作により自動停止"
        let names = offer.projectNames.joined(separator: " / ")
        content.body = "\(reasonText): \(names)"
        content.sound = .default
        content.categoryIdentifier = Self.categoryId

        let request = UNNotificationRequest(
            identifier: "task-timer-resume-\(offer.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        switch response.actionIdentifier {
        case Self.resumeActionId, UNNotificationDefaultActionIdentifier:
            onResume?()
        case Self.dismissActionId:
            onDismiss?()
        default:
            break
        }
        completionHandler()
    }
}
