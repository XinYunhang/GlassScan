import Foundation
import UserNotifications

enum NotificationHelper {
    private static let ujingOrderPrefix = "ujing_order_done_"
    private static let studyDDLPrefix = "chaoxing_ddl_"

    static func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func scheduleLaundryDone(orderId: String, deviceName: String, isDryer: Bool, inSeconds seconds: Int) {
        let id = "\(ujingOrderPrefix)\(orderId)"
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])

        guard seconds > 10 else { return }
        requestAuthorizationIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = isDryer ? "U净 · 衣物已烘干" : "U净 · 衣物已洗完"
        content.body = "「\(deviceName)」已完成，记得及时去取衣物"
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(seconds), repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        center.add(request)
    }

    static func cancelLaundryDone(orderId: String) {
        let id = "\(ujingOrderPrefix)\(orderId)"
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    static func syncStudyDDLNotifications(items: [ChaoxingDDLItem]) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let oldIDs = requests
                .map(\.identifier)
                .filter { $0.hasPrefix(studyDDLPrefix) }
            if !oldIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            }

            let now = Date()
            let pending = items.filter { !$0.isCompleted && ($0.deadlineDate ?? .distantPast) > now }
            guard !pending.isEmpty else { return }
            requestAuthorizationIfNeeded()

            let offsets: [(label: String, seconds: TimeInterval)] = [
                ("24h", 24 * 3600),
                ("3h", 3 * 3600),
                ("1h", 3600)
            ]

            var scheduled = 0
            for item in pending.prefix(15) {
                guard let deadline = item.deadlineDate else { continue }
                for offset in offsets {
                    guard scheduled < 40 else { return }
                    let fireDate = deadline.addingTimeInterval(-offset.seconds)
                    let interval = fireDate.timeIntervalSince(now)
                    guard interval > 60 else { continue }

                    let content = UNMutableNotificationContent()
                    let kindLabel = item.kind == .exam ? "考试提醒" : "作业 DDL"
                    content.title = "学习通 · \(kindLabel)（还剩 \(offset.label)）"
                    let coursePrefix = item.courseName.isEmpty ? "" : "【\(item.courseName)】"
                    content.body = "\(coursePrefix)\(item.title) 即将截止，记得及时前往学习通提交"
                    content.sound = .default

                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                    let reqId = "\(studyDDLPrefix)\(item.id)_\(offset.label)"
                    center.add(UNNotificationRequest(identifier: reqId, content: content, trigger: trigger))
                    scheduled += 1
                }
            }
        }
    }
}
