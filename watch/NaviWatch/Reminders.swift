import Foundation
import UserNotifications
import WatchKit

/// Schedules reminders on the watch, so they go off when the iPhone is elsewhere. They have the same identifiers as the
/// iPhone's, so the system can tell the two are one reminder. Reminders that came due before a sync are left to the iPhone.
@MainActor
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Reminders()
    private let center = UNUserNotificationCenter.current()
    private static let prefix = "reminder:"

    func start() {
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: "task", actions: [
            // Opens the app: the watch can only reach the iPhone from an app that is open.
            UNNotificationAction(identifier: "done", title: "Mark done", options: .foreground),
            UNNotificationAction(identifier: "snooze", title: "Remind me in 1 hour"),
        ], intentIdentifiers: [])])
    }

    private var latest: WatchSnapshot?
    private var running: Task<Void, Never>?

    /// Makes notifications match the tasks. Runs one at a time, always with the newest tasks.
    func sync(_ snapshot: WatchSnapshot) {
        latest = snapshot
        guard running == nil else { return }
        running = Task {
            while let next = latest { latest = nil; await run(next) }
            running = nil
        }
    }
    /// Waits until the notifications match, before the system suspends the app.
    func settle() async { await running?.value }

    private func run(_ snapshot: WatchSnapshot) async {
        // The demo sends reminders only when a test wants them. Otherwise one could go off later and cover another test.
        let isWanted = !WatchStore.shared.isDemo || CommandLine.arguments.contains("-reminder")
        guard snapshot.isConnected, isWanted else { center.removeAllPendingNotificationRequests(); center.removeAllDeliveredNotifications(); return }
        let plan = ReminderPlan(tasks: snapshot.tasks, known: [], now: Date())
        // Never from the background, where nobody sees the question. Opening the app asks.
        let mayAsk = WKApplication.shared().applicationState == .active
        if mayAsk, !plan.upcoming.isEmpty { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
        let wanted = Set(plan.upcoming.map { Self.prefix + $0.id })
        func isOutdated(_ request: UNNotificationRequest) -> Bool { (request.content.userInfo["keys"] as? [String]).map { !plan.isCurrent($0) } ?? false }
        let stale = await center.pendingNotificationRequests().filter { isOutdated($0) || ($0.identifier.hasPrefix(Self.prefix) && !wanted.contains($0.identifier)) }
        center.removePendingNotificationRequests(withIdentifiers: stale.map(\.identifier))
        let finished = await center.deliveredNotifications().map(\.request).filter(isOutdated)
        center.removeDeliveredNotifications(withIdentifiers: finished.map(\.identifier))
        for item in plan.upcoming {
            guard let when = Day.components(item.at) else { continue }
            let content = content(title: item.title, task: item.taskId, keys: item.keys)
            try? await center.add(UNNotificationRequest(identifier: Self.prefix + item.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
    }

    private func content(title: String, task: String, keys: [String]) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.sound = .default
        content.categoryIdentifier = "task"
        content.threadIdentifier = "reminders"
        content.userInfo = ["task": task, "keys": keys]
        return content
    }

    // Show reminders even while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let content = response.notification.request.content, action = response.actionIdentifier
        let task = content.userInfo["task"] as? String, keys = content.userInfo["keys"] as? [String], title = content.title
        Task { @MainActor in
            if let task, let keys {
                if action == "done" { await markDone(task: task, keys: keys, title: title) }
                if action == "snooze" { await add("snooze:" + (keys.last ?? task), self.content(title: title, task: task, keys: keys), after: 3600) }
            }
            done()
        }
    }

    private func markDone(task: String, keys: [String], title: String) async {
        do {
            try await WatchStore.shared.completeFromReminder(taskId: task, keys: keys)
            await settle()
        } catch {
            let content = UNMutableNotificationContent()
            content.title = "Not marked done: \(title)"
            content.body = error.localizedDescription
            await add("failed:\(task)", content, after: nil)
        }
    }
    /// The task is done after all.
    func clearFailure(task: String) { center.removeDeliveredNotifications(withIdentifiers: ["failed:\(task)"]) }
    private func add(_ id: String, _ content: UNNotificationContent, after seconds: Double?) async {
        let trigger = seconds.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
