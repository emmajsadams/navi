import SwiftUI

struct TodayView: View {
    @Environment(Store.self) private var store
    @State private var showAllOverdue = false

    var body: some View {
        let today = Day.string(Date()), week = Day.add(7, to: today)
        let due = store.tasks.filter { $0.dueDate == today }.sorted(by: NaviTask.urgentFirst)
        let overdue = store.tasks.filter { ($0.dueDate ?? "9999") < today }.sorted(by: NaviTask.urgentFirst)
        let upcoming = store.tasks.filter { ($0.dueDate ?? "") > today && $0.dueDate! <= week }.sorted(by: NaviTask.dueFirst)
        TaskScreen(title: "Today", draft: TaskDraft(dueDate: today)) {
            SyncProblemRow()
            Section("Due today") {
                if due.isEmpty { Text("Nothing due today").foregroundStyle(.secondary) }
                ForEach(due) { TaskRow(task: $0, showsDue: false) }
            }
            if !overdue.isEmpty {
                Section("Overdue (\(overdue.count))") {
                    ForEach(showAllOverdue ? overdue : Array(overdue.prefix(5))) { TaskRow(task: $0) }
                    if overdue.count > 5 { Button(showAllOverdue ? "Show fewer" : "Show all \(overdue.count)") { withAnimation { showAllOverdue.toggle() } } }
                }
            }
            if !upcoming.isEmpty { Section("Next 7 days") { ForEach(upcoming) { TaskRow(task: $0) } } }
        }
    }
}

private enum TaskFilter: Hashable {
    case all, reminder, undated, project(String), noProject
    var title: String {
        switch self { case .all: "All tasks"; case .reminder: "With a reminder"; case .undated: "No due date"; case .project(let name): name; case .noProject: "No project" }
    }
    var icon: String {
        switch self { case .all: "tray.full"; case .reminder: "bell"; case .undated: "calendar.badge.minus"; case .project: "folder"; case .noProject: "questionmark.folder" }
    }
    func includes(_ task: NaviTask) -> Bool {
        switch self { case .all: true; case .reminder: task.remindAt != nil; case .undated: task.dueDate == nil; case .project(let name): task.project == name; case .noProject: task.project == nil }
    }
    var draft: TaskDraft { if case .project(let name) = self { TaskDraft(project: name) } else { TaskDraft() } }
}

/// Projects and tasks side by side when there is room, as on an open iPhone Duo; one at a time otherwise.
struct BrowseView: View {
    @Environment(Store.self) private var store
    @Environment(\.horizontalSizeClass) private var width
    @State private var search = ""
    @State private var chosen: TaskFilter?
    @State private var column = NavigationSplitViewColumn.sidebar
    @State private var adding: NewTask?

    var body: some View {
        let words = search.split(separator: " ")
        let found = store.tasks.filter { t in words.allSatisfy { "\(t.title) \(t.description) \(t.project ?? "") \(t.labels.joined(separator: " "))".localizedStandardContains($0) } }
        NavigationSplitView(preferredCompactColumn: $column) {
            List(selection: $chosen) {
                SyncProblemRow()
                if words.isEmpty {
                    Section { ForEach([TaskFilter.all, .reminder, .undated], id: \.self, content: link) }
                    Section("Projects") {
                        ForEach(store.projects, id: \.name) { link(.project($0.name)) }
                        if store.tasks.contains(where: TaskFilter.noProject.includes) { link(.noProject) }
                    }
                } else if found.isEmpty { ContentUnavailableView.search(text: search) }
                else { ForEach(found.sorted(by: NaviTask.dueFirst)) { TaskRow(task: $0) } }
            }
            // Side by side, the list on the right already has these.
            .modifier(TaskChrome(title: "Tasks", add: width == .regular ? nil : { adding = NewTask(draft: TaskDraft()) }))
            .searchable(text: $search, prompt: "Search open tasks")
        } detail: {
            let filter = chosen ?? .all
            let tasks = store.tasks.filter(filter.includes).sorted(by: NaviTask.dueFirst)
            List {
                SyncProblemRow()
                if tasks.isEmpty { Text("No open tasks").foregroundStyle(.secondary) }
                ForEach(tasks) { TaskRow(task: $0) }
            }
            .modifier(TaskChrome(title: filter.title) { adding = NewTask(draft: filter.draft) })
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: chosen) { column = chosen == nil ? .sidebar : .detail }
        .sheet(item: $adding) { TaskEditor(draft: $0.draft) } // above both columns, which are rebuilt when the phone folds
    }

    private func link(_ filter: TaskFilter) -> some View {
        NavigationLink(value: filter) { Label(filter.title, systemImage: filter.icon).badge(store.tasks.filter(filter.includes).count) }
    }
}

private struct NewTask: Identifiable { let id = UUID(); var draft: TaskDraft }

private struct TaskScreen<Rows: View>: View {
    let title: String, draft: TaskDraft
    @ViewBuilder let rows: Rows
    @State private var adding: NewTask?
    var body: some View {
        NavigationStack { List { rows }.modifier(TaskChrome(title: title) { adding = NewTask(draft: draft) }) }
            .sheet(item: $adding) { TaskEditor(draft: $0.draft) }
    }
}

/// What every list of tasks has around it.
private struct TaskChrome: ViewModifier {
    @Environment(Store.self) private var store
    let title: String, add: (() -> Void)?
    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .refreshable { await store.refresh() }
            .toolbar { if let add { Button("Add task", systemImage: "plus", action: add) } }
            .safeAreaInset(edge: .bottom) { if add != nil { UndoBar() } }
            .animation(.default, value: store.tasks)
    }
}

private struct UndoBar: View {
    @Environment(Store.self) private var store
    var body: some View {
        if let undo = store.undo {
            let task = undo.task
            HStack {
                Text(task.recurrence == nil ? "Done: \(task.title)" : "Done until next time: \(task.title)").lineLimit(1)
                Spacer()
                Button("Undo") { Task { await store.attempt { try await store.undoComplete(undo) } } }.fontWeight(.semibold)
            }
            .font(.subheadline).padding(.horizontal, 16).padding(.vertical, 12)
            .background(.regularMaterial, in: .capsule).padding(.horizontal).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct TaskRow: View {
    @Environment(Store.self) private var store
    let task: NaviTask
    var showsDue = true
    @State private var working = false

    var body: some View {
        let today = Day.string(Date())
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button { run { try await store.complete(task) } } label: {
                Image(systemName: working ? "circle.dotted" : "circle").font(.title3).foregroundStyle(Self.color(task.priority))
                    .frame(minWidth: 28, minHeight: 32).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(working).accessibilityLabel("Complete \(task.title)")
            Button { store.openedTask = task.id } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    FlowText(parts: details(today)).font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityHint("Opens the task")
        }
        .swipeActions(edge: .leading) { Button("Tomorrow", systemImage: "sunrise") { run { try await store.reschedule(task, to: Day.add(1, to: today)) } }.tint(.orange) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button("Trash", systemImage: "trash", role: .destructive) { run { try await store.trash(task) } } }
    }

    private func run(_ change: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        Task { await store.attempt(change); working = false }
    }

    private func details(_ today: String) -> [FlowText.Part] {
        var parts: [FlowText.Part] = []
        if showsDue, let due = task.dueDate { parts.append(.init(icon: "calendar", text: Day.label(due, today: today), color: due < today ? .red : .secondary)) }
        if let remind = task.remindAt { parts.append(.init(icon: "bell", text: Day.reminderLabel(remind, dueDate: task.dueDate, today: today))) }
        if let repeats = task.recurrence { parts.append(.init(icon: "repeat", text: repeats.label)) }
        if let parent = task.parentId.flatMap({ id in store.tasks.first { $0.id == id } }) { parts.append(.init(icon: "arrow.turn.down.right", text: parent.title)) }
        if let project = task.project { parts.append(.init(icon: "folder", text: project)) }
        return parts
    }

    static func color(_ priority: Int) -> Color { [1: .red, 2: .orange, 3: .blue][priority] ?? .secondary }
}

/// Icon and text pairs joined into one Text, so they wrap at any text size.
private struct FlowText: View {
    struct Part { var icon: String; var text: String; var color: Color = .secondary }
    let parts: [Part]
    var body: some View {
        if !parts.isEmpty {
            parts.enumerated().reduce(Text("")) { line, item in
                line + Text(item.offset == 0 ? "" : "   ") + (Text(Image(systemName: item.element.icon)) + Text("\u{00A0}\(item.element.text)")).foregroundStyle(item.element.color)
            }.multilineTextAlignment(.leading)
        }
    }
}
