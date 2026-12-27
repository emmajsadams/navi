import Foundation

/// What to show for one day, by the same rules as the iPhone app's Today screen.
struct DueTasks: Equatable {
    var today: [NaviTask]
    var overdue: [NaviTask]
    /// Due or overdue tasks the phone could not fit in its message.
    var leftOut = 0
    var count: Int { today.count + overdue.count + leftOut }

    init(_ snapshot: WatchSnapshot?, on day: String = Day.string(Date())) {
        let tasks = snapshot?.tasks ?? []
        today = tasks.filter { $0.dueDate == day }.sorted(by: NaviTask.urgentFirst)
        overdue = tasks.filter { ($0.dueDate ?? "9999") < day }.sorted(by: NaviTask.urgentFirst)
        leftOut = snapshot?.leftOut ?? 0
    }

    /// One short line, such as "2 today, 1 overdue".
    var summary: String {
        let parts = [today.isEmpty ? nil : "\(today.count) today", overdue.isEmpty ? nil : "\(overdue.count) overdue", leftOut == 0 ? nil : "\(leftOut) more"]
        return count == 0 ? "Nothing due" : parts.compactMap { $0 }.joined(separator: ", ")
    }
}
