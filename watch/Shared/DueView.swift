import SwiftUI
import WidgetKit

struct DueEntry: TimelineEntry {
    var date: Date
    /// Nil until the iPhone app is connected.
    var due: DueTasks?
}

struct DueProvider: TimelineProvider {
    /// One entry now and one at each midnight, so the count is right even if the watch hears nothing for days.
    static func entries(_ snapshot: WatchSnapshot?, now: Date) -> [DueEntry] {
        guard let snapshot, snapshot.isConnected else { return [DueEntry(date: now)] }
        let today = Day.string(now)
        return [DueEntry(date: now, due: DueTasks(snapshot, on: today))] + (1...7).compactMap { n in
            let day = Day.add(n, to: today)
            return Day.date(day).map { DueEntry(date: $0, due: DueTasks(snapshot, on: day)) }
        }
    }
    static var sample: DueEntry {
        let now = Date(), today = Day.string(now)
        let tasks = [NaviTask(id: "1", title: "Send the invoice", dueDate: today), NaviTask(id: "2", title: "Water the ferns", dueDate: today)]
        return DueEntry(date: now, due: DueTasks(WatchSnapshot(tasks: tasks, isConnected: true, lastSync: now)))
    }

    func placeholder(in context: Context) -> DueEntry { Self.sample }
    func getSnapshot(in context: Context, completion: @escaping (DueEntry) -> Void) {
        completion(context.isPreview ? Self.sample : Self.entries(SavedTasks.load()?.snapshot, now: Date())[0])
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DueEntry>) -> Void) {
        completion(Timeline(entries: Self.entries(SavedTasks.load()?.snapshot, now: Date()), policy: .atEnd))
    }
}

struct DueView: View {
    let entry: DueEntry
    let family: WidgetFamily

    var body: some View {
        let due = entry.due
        switch family {
        case .accessoryInline: Text(due?.summary ?? "Open Navi")
        case .accessoryCorner:
            count.widgetCurvesContent().widgetLabel(due?.summary ?? "Open Navi")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(due?.summary ?? "Navi").font(.headline).foregroundStyle(due?.overdue.isEmpty == false ? Color("Overdue") : Color("AccentColor")).widgetAccentable()
                if let due {
                    ForEach((due.today + due.overdue).prefix(2)) { Text($0.title).lineLimit(1).privacySensitive() }
                } else { Text("Open it on your iPhone") }
            }.frame(maxWidth: .infinity, alignment: .leading)
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: -2) {
                    count
                    if let due, due.count > 0 { Text("due").font(.system(size: 11)) }
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel(due?.summary ?? "Open Navi")
        }
    }

    @ViewBuilder private var count: some View {
        if let due = entry.due {
            if due.count == 0 { Image(systemName: "checkmark").font(.title3).widgetAccentable() }
            else { Text("\(due.count)").font(.system(.title2, design: .rounded).weight(.semibold)).minimumScaleFactor(0.6).foregroundStyle(due.overdue.isEmpty ? Color("AccentColor") : Color("Overdue")).widgetAccentable() }
        } else { Text("–").font(.title2) }
    }
}
