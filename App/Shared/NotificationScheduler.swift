import Foundation
import UserNotifications
import ListwerkCore

/// Plant lokale Mitteilungen aus den Erinnerungen der Einträge (höchstens 64, siehe ReminderPlanner).
/// Mitteilungen haben die Knöpfe „Erledigt“ und „In 1 Stunde“.
enum NotificationScheduler {
    static let category = "TASK"
    static let doneAction = "DONE"
    static let snoozeAction = "SNOOZE"
    /// Zurückgestellte Mitteilungen überstehen das Neuplanen (siehe `reschedule`).
    static let snoozePrefix = "snooze-"
    static let snoozeSeconds: TimeInterval = 3600

    private static let handler = Handler()

    /// Einmal beim Start: Knöpfe anmelden und Antworten entgegennehmen.
    @MainActor static func install() {
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([UNNotificationCategory(
            identifier: category,
            actions: [UNNotificationAction(identifier: doneAction, title: L("Erledigt"), options: []),
                      UNNotificationAction(identifier: snoozeAction, title: L("In 1 Stunde"), options: [])],
            intentIdentifiers: [])])
        center.delegate = handler
    }

    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func reschedule(records: [TaskRecord]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { !$0.hasPrefix(snoozePrefix) })
        let plan = ReminderPlanner.plan(records: records, now: Date())
        for p in plan {
            let content = UNMutableNotificationContent()
            content.title = p.title
            content.body = p.body
            content.sound = .default
            content.categoryIdentifier = category
            content.userInfo = ["list": p.listHref, "uid": p.uid]
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: p.id, content: content, trigger: trigger))
        }
    }

    /// Dieselbe Mitteilung in einer Stunde erneut.
    static func snooze(_ content: UNNotificationContent, uid: String) async {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: snoozeSeconds, repeats: false)
        let id = snoozePrefix + uid + "-" + String(Int(Date().timeIntervalSince1970))
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    private final class Handler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        // Auch zeigen, wenn die App vorne ist (Menüleisten-App ist oft aktiv).
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
            -> UNNotificationPresentationOptions { [.banner, .sound, .list] }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            let info = response.notification.request.content.userInfo
            guard let list = info["list"] as? String, let uid = info["uid"] as? String else { return }
            let id = list + "|" + uid
            switch response.actionIdentifier {
            case NotificationScheduler.doneAction:
                await MainActor.run { AppModel.shared?.complete(id: id) }
            case NotificationScheduler.snoozeAction:
                await NotificationScheduler.snooze(response.notification.request.content, uid: uid)
            case UNNotificationDefaultActionIdentifier:
                await MainActor.run { AppModel.shared?.reveal(id) }
            default: break
            }
        }
    }
}
