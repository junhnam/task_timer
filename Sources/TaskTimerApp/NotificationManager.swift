import Foundation
import TaskTimerCore
import UserNotifications

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private static let resumeCategoryId = "TASK_TIMER_RESUME_CATEGORY"
    private static let resumeActionId = "TASK_TIMER_RESUME_ACTION"
    private static let dismissActionId = "TASK_TIMER_DISMISS_ACTION"

    private static let autoResumedCategoryId = "TASK_TIMER_AUTO_RESUMED_CATEGORY"
    private static let undoAutoResumeActionId = "TASK_TIMER_UNDO_AUTO_RESUME_ACTION"

    private let isAvailable: Bool
    private var onResume: (@Sendable () -> Void)?
    private var onDismiss: (@Sendable () -> Void)?
    private var onUndoAutoResume: (@Sendable ([UUID]) -> Void)?

    override init() {
        let bundleURL = Bundle.main.bundleURL
        let hasBundleId = Bundle.main.bundleIdentifier != nil
        self.isAvailable = (bundleURL.pathExtension == "app" && hasBundleId)
        super.init()
    }

    func configure(
        onResume: @escaping @Sendable () -> Void,
        onDismiss: @escaping @Sendable () -> Void,
        onUndoAutoResume: @escaping @Sendable ([UUID]) -> Void
    ) {
        self.onResume = onResume
        self.onDismiss = onDismiss
        self.onUndoAutoResume = onUndoAutoResume
        guard isAvailable else { return }

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let resumeAction = UNNotificationAction(identifier: Self.resumeActionId, title: "再開する", options: [])
        let dismissAction = UNNotificationAction(identifier: Self.dismissActionId, title: "閉じる", options: [])
        let resumeCategory = UNNotificationCategory(
            identifier: Self.resumeCategoryId,
            actions: [resumeAction, dismissAction],
            intentIdentifiers: [],
            options: []
        )

        let undoAction = UNNotificationAction(identifier: Self.undoAutoResumeActionId, title: "取り消す（停止）", options: [.destructive])
        let autoResumedCategory = UNNotificationCategory(
            identifier: Self.autoResumedCategoryId,
            actions: [undoAction],
            intentIdentifiers: [],
            options: []
        )

        center.setNotificationCategories([resumeCategory, autoResumedCategory])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func sendResumeReminder(offer: ResumeOffer) {
        guard isAvailable else { return }

        let content = UNMutableNotificationContent()
        content.title = "タイマーを再開しますか？"
        let reasonText: String
        switch offer.stopReason {
        case .sleep: reasonText = "スリープにより自動停止"
        case .screenLock: reasonText = "画面ロックにより自動停止"
        default: reasonText = "無操作により自動停止"
        }
        let names = offer.projectNames.joined(separator: " / ")
        content.body = "\(reasonText): \(names)"
        content.sound = .default
        content.categoryIdentifier = Self.resumeCategoryId

        let request = UNNotificationRequest(
            identifier: "task-timer-resume-\(offer.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func sendAutoResumedNotification(info: AutoResumeNotificationInfo) {
        guard isAvailable else { return }

        let content = UNMutableNotificationContent()
        content.title = info.triggerSource == .appSwitch
            ? "関連アプリ検知で計測を開始しました"
            : "タイマーを自動再開しました"
        content.body = info.projectNames.joined(separator: " / ")
        content.categoryIdentifier = Self.autoResumedCategoryId
        content.userInfo = ["projectIds": info.projectIds.map(\.uuidString)]

        let request = UNNotificationRequest(
            identifier: "task-timer-autoresumed-\(info.id.uuidString)",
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
        case Self.resumeActionId:
            onResume?()
        case Self.dismissActionId:
            onDismiss?()
        case Self.undoAutoResumeActionId:
            let idStrings = response.notification.request.content.userInfo["projectIds"] as? [String] ?? []
            let ids = idStrings.compactMap(UUID.init(uuidString:))
            onUndoAutoResume?(ids)
        case UNNotificationDefaultActionIdentifier:
            if response.notification.request.content.categoryIdentifier == Self.resumeCategoryId {
                onResume?()
            }
        default:
            break
        }
        completionHandler()
    }
}
