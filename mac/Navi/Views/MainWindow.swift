import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @Environment(\.undoManager) private var undoManager

    /// "-connect YES" with sample data, so tests can see this screen without touching a real connection.
    private static let showsConnecting = CommandLine.arguments.contains("-demo") && CommandLine.arguments.contains("-connect")

    var body: some View {
        @Bindable var model = model
        @Bindable var store = store
        Group {
            if store.isConnected, !Self.showsConnecting {
                NavigationSplitView {
                    Sidebar().navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 300)
                } content: {
                    Group { if model.place == .notes { NoteList() } else if model.place == .memory { MemoryList() } else { TaskList() } }
                        .background(Color.paper)
                        .navigationSplitViewColumnWidth(min: 300, ideal: 400, max: 640)
                } detail: {
                    Group {
                        if model.place == .notes {
                            if let note = model.note { NoteDetail(edit: note).id(ObjectIdentifier(note)) } else { Nothing(title: "No note open", detail: "Pick one from the list.") }
                        } else if model.place == .memory {
                            if let memory = model.memory { MemoryDetail(memory: memory).id(memory.id) } else { Nothing(title: "No memory open", detail: "Pick one from the list.") }
                        } else {
                            if let task = model.task { TaskDetail(edit: task).id(ObjectIdentifier(task)) } else { Nothing(title: "No task open", detail: "Pick one from the list.") }
                        }
                    }
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.paper)
                }
                .searchable(text: $model.search, isPresented: $model.isSearching, prompt: model.place == .notes ? "Search notes" : model.place == .memory ? "Search memory" : "Search open tasks")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        if model.place == .notes { Button("Add note", systemImage: "plus") { model.startNote() }.help("Add a note") }
                        else if model.place == .memory { Button("Add memory", systemImage: "plus") { model.startMemory() }.help("Add a memory") }
                        else { Button("Add task", systemImage: "plus") { model.startTask() }.help("Add a task") }
                    }
                }
            } else { ConnectView() }
        }
        .foregroundStyle(Color.ink)
        .frame(minWidth: 820, minHeight: 460)
        .background(Color.paper)
        .toolbarBackground(Color.paper, for: .windowToolbar)
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .onChange(of: model.place) { if model.place == .notes || model.search.isEmpty { return }; model.isSearching = true }
        .sheet(item: $model.newTask) { NewTaskSheet(edit: $0) }
        .sheet(item: $model.newNote) { NewNoteSheet(edit: $0) }
        .sheet(item: $model.memoryEdit) { MemorySheet(edit: $0) }
        .modifier(FailureAlert(text: Binding { model.isAdding ? nil : store.failure } set: { store.failure = $0 }))
        .confirmationDialog("Move “\(model.trashing?.title ?? "")” to the trash?", isPresented: Binding { model.trashing != nil } set: { if !$0 { model.trashing = nil } }, presenting: model.trashing) { task in
            Button("Move to Trash", role: .destructive) { Task { await model.trash(task) } }
        } message: { task in Text((model.tasks[task.id]?.isChanged == true ? "Your unsaved changes to it will be lost. " : "") + "Navi keeps it in the trash. This app can't restore it yet, but any AI connected to Navi can.") }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @FocusState private var focused: Bool

    private struct Row: Identifiable { var title: String, icon: String, count: Int, place: AppModel.Place; var id: AppModel.Place { place } }

    var body: some View {
        let today = Day.string(Date()), loose = store.tasks.filter { $0.project == nil }.count
        let first = [Row(title: "Today", icon: "sun.max", count: store.tasks.filter { ($0.dueDate ?? "9999") <= today }.count, place: .today)]
        let tasks = [
            Row(title: "All tasks", icon: "tray.full", count: store.tasks.count, place: .all),
            Row(title: "With a reminder", icon: "bell", count: store.tasks.filter { $0.remindAt != nil }.count, place: .reminders),
            Row(title: "No due date", icon: "calendar.badge.minus", count: store.tasks.filter { $0.dueDate == nil }.count, place: .undated),
        ]
        let projects = store.projects.map { Row(title: $0.name, icon: "folder", count: $0.count, place: .project($0.name)) }
            + (loose > 0 && !store.projects.isEmpty ? [Row(title: "No project", icon: "questionmark.folder", count: loose, place: .noProject)] : [])
        let notes = [Row(title: "Notes", icon: "note.text", count: 0, place: .notes), Row(title: "Memory", icon: "brain", count: store.memories?.waiting.count ?? 0, place: .memory)]
        let order = (first + tasks + projects + notes).map(\.place)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    group("", first)
                    group("Tasks", tasks)
                    if !projects.isEmpty { group("Projects", projects) }
                    group("", notes)
                }.padding(.horizontal, 10).padding(.vertical, 4)
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.downArrow) { move(1, in: order, scroll) }
            .onKeyPress(.upArrow) { move(-1, in: order, scroll) }
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) { SyncStatus() }
    }

    private func group(_ title: String, _ rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if !title.isEmpty { SectionTitle(title).padding(.leading, 4).padding(.bottom, 4) }
            ForEach(rows) { row in
                let selected = model.place == row.place
                Button { model.place = row.place; focused = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: row.icon).foregroundStyle(selected ? Color.accent : .inkQuiet).frame(width: 20)
                        Text(row.title).lineLimit(1)
                        Spacer(minLength: 4)
                        if row.count > 0 { Text("\(row.count)").font(.caption).monospacedDigit().foregroundStyle(Color.inkQuiet) }
                    }
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(selected ? Color.selected : .clear, in: .rect(cornerRadius: 7)).modifier(KeyboardHere(on: selected && focused)).contentShape(.rect)
                }
                .buttonStyle(.plain).id(row.place)
                .accessibilityLabel(row.count > 0 ? "\(row.title), \(row.count)" : row.title).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("place-\(row.title)")
            }
        }
    }
    private func move(_ step: Int, in order: [AppModel.Place], _ scroll: ScrollViewProxy) -> KeyPress.Result {
        let next = (model.place.flatMap { order.firstIndex(of: $0) } ?? 0) + step
        guard order.indices.contains(next) else { return .handled }
        model.place = order[next]
        scroll.scrollTo(order[next])
        return .handled
    }
}

/// Says plainly when the lists may be out of date.
private struct SyncStatus: View {
    @Environment(Store.self) private var store
    var body: some View {
        if let problem = store.syncProblem {
            VStack(alignment: .leading, spacing: 4) {
                Label(problem, systemImage: "wifi.exclamationmark").foregroundStyle(Color.overdue)
                if let at = store.lastSync { Text("Showing tasks from \(at.formatted(.relative(presentation: .named))).").foregroundStyle(Color.inkQuiet) }
            }.font(.caption).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
