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
            Section {
                if due.isEmpty { Text("Nothing due today").foregroundStyle(Color(.secondaryText)).panelRow() }
                ForEach(due) { TaskRow(task: $0, showsDue: false) }
            } header: { Text("Due today").quiet }
            if !overdue.isEmpty {
                Section {
                    ForEach(showAllOverdue ? overdue : Array(overdue.prefix(5))) { TaskRow(task: $0) }
                    if overdue.count > 5 { Button(showAllOverdue ? "Show fewer" : "Show all \(overdue.count)") { withAnimation { showAllOverdue.toggle() } }.panelRow() }
                } header: { Text("Overdue (\(overdue.count))").quiet }
            }
            if !upcoming.isEmpty { Section { ForEach(upcoming) { TaskRow(task: $0) } } header: { Text("Next 7 days").quiet } }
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
    @State private var adding: NewTask?

    var body: some View {
        let words = search.split(separator: " ")
        let found = store.tasks.filter { t in words.allSatisfy { "\(t.title) \(t.description) \(t.project ?? "") \(t.labels.joined(separator: " "))".localizedStandardContains($0) } }
        Columns(open: $chosen) { selection in
            List(selection: selection) {
                SyncProblemRow()
                if words.isEmpty {
                    Section { ForEach([TaskFilter.all, .reminder, .undated], id: \.self, content: link) }
                    Section {
                        ForEach(store.projects, id: \.name) { link(.project($0.name)) }
                        if store.tasks.contains(where: TaskFilter.noProject.includes) { link(.noProject) }
                    } header: { Text("Projects").quiet }
                } else if found.isEmpty { NothingFound(text: search) }
                else { ForEach(found.sorted(by: NaviTask.dueFirst)) { TaskRow(task: $0) } }
            }
            .panels()
            // Side by side, the list on the right already has these.
            .modifier(TaskChrome(title: "Tasks", add: width == .regular ? nil : { adding = NewTask(draft: TaskDraft()) }))
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: width == .regular ? .always : .automatic), prompt: "Search open tasks")
        } detail: { open in
            let filter = open ?? .all
            let tasks = store.tasks.filter(filter.includes).sorted(by: NaviTask.dueFirst)
            List {
                SyncProblemRow()
                if tasks.isEmpty { Text("No open tasks").foregroundStyle(Color(.secondaryText)).panelRow() }
                ForEach(tasks) { TaskRow(task: $0) }
            }
            .panels()
            .modifier(TaskChrome(title: filter.title) { adding = NewTask(draft: filter.draft) })
        }
        .sheet(item: $adding) { TaskEditor(draft: $0.draft) } // above both columns, which are rebuilt when the phone folds
    }

    private func link(_ filter: TaskFilter) -> some View {
        NavigationLink(value: filter) { Label(filter.title, systemImage: filter.icon).badge(Text("\(store.tasks.filter(filter.includes).count)").foregroundStyle(Color(.secondaryText))) }
            .panelRow(selected: width == .regular && filter == (chosen ?? .all))
    }
}

private struct NewTask: Identifiable { let id = UUID(); var draft: TaskDraft }

private struct TaskScreen<Rows: View>: View {
    let title: String, draft: TaskDraft
    @ViewBuilder let rows: Rows
    @State private var adding: NewTask?
    var body: some View {
        NavigationStack { List { rows }.panels().modifier(TaskChrome(title: title) { adding = NewTask(draft: draft) }) }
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
                Image(systemName: working ? "circle.dotted" : "circle").font(.title3).foregroundStyle(Color(isLate(today) ? .overdue : .secondaryText))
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
        .panelRow()
        .swipeActions(edge: .leading) { Button("Tomorrow", systemImage: "sunrise") { run { try await store.reschedule(task, to: Day.add(1, to: today)) } }.tint(Color(.swipe)) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button("Trash", systemImage: "trash", role: .destructive) { run { try await store.trash(task) } }.tint(Color(.swipe)) }
    }

    private func run(_ change: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        Task { await store.attempt(change); working = false }
    }

    private func details(_ today: String) -> [FlowText.Part] {
        var parts: [FlowText.Part] = []
        // In words: the one strong colour is kept for overdue.
        if let name = [1: "Urgent", 2: "High", 3: "Medium"][task.priority] { parts.append(.init(icon: "flag", text: name)) }
        if showsDue, let due = task.dueDate { parts.append(.init(icon: "calendar", text: Day.label(due, today: today), color: Color(due < today ? .overdue : .secondaryText))) }
        if let remind = task.remindAt { parts.append(.init(icon: "bell", text: Day.reminderLabel(remind, dueDate: task.dueDate, today: today))) }
        if let repeats = task.recurrence { parts.append(.init(icon: "repeat", text: repeats.label)) }
        if let parent = task.parentId.flatMap({ id in store.tasks.first { $0.id == id } }) { parts.append(.init(icon: "arrow.turn.down.right", text: parent.title)) }
        if let project = task.project { parts.append(.init(icon: "folder", text: project)) }
        return parts
    }

    private func isLate(_ today: String) -> Bool { task.dueDate.map { $0 < today } ?? false }
}

/// Icon and text pairs joined into one Text, so they wrap at any text size.
private struct FlowText: View {
    struct Part { var icon: String; var text: String; var color = Color(.secondaryText) }
    let parts: [Part]
    var body: some View {
        if !parts.isEmpty {
            parts.enumerated().reduce(Text("")) { line, item in
                line + Text(item.offset == 0 ? "" : "   ") + (Text(Image(systemName: item.element.icon)) + Text("\u{00A0}\(item.element.text)")).foregroundStyle(item.element.color)
            }.multilineTextAlignment(.leading)
        }
    }
}
