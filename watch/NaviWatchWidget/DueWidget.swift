import SwiftUI
import WidgetKit

@main
struct DueWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "due", provider: DueProvider()) { entry in
            DueEntryView(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Due today")
        .description("How many tasks are due or overdue.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct DueEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DueEntry
    var body: some View { DueView(entry: entry, family: family) }
}
