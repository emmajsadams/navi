import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var model = model
        @Bindable var store = store
        Group {
            if store.isConnected {
                NavigationSplitView {
                    Sidebar().navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 300)
                } content: {
                    Group { if model.place == .notes { NoteList() } else { TaskList() } }
                        .background(Color.paper)
                        .navigationSplitViewColumnWidth(min: 300, ideal: 400, max: 640)
                } detail: {
                    Group {
                        if model.place == .notes {
                            if let note = model.note { NoteDetail(edit: note).id(ObjectIdentifier(note)) } else { Nothing(title: "No note open", detail: "Pick one from the list.") }
                        } else {
                            if let task = model.task { TaskDetail(edit: task).id(ObjectIdentifier(task)) } else { Nothing(title: "No task open", detail: "Pick one from the list.") }
                        }
                    }
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.paper)
                }
                .searchable(text: $model.search, isPresented: $model.isSearching, prompt: model.place == .notes ? "Search notes" : "Search open tasks")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        if model.place == .notes { Button("Add note", systemImage: "plus") { model.startNote() }.help("Add a note") }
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
        .modifier(FailureAlert(text: Binding { model.newTask == nil && model.newNote == nil ? store.failure : nil } set: { store.failure = $0 }))
        .confirmationDialog("Move “\(model.trashing?.title ?? "")” to the trash?", isPresented: Binding { model.trashing != nil } set: { if !$0 { model.trashing = nil } }, presenting: model.trashing) { task in
            Button("Move to Trash", role: .destructive) { Task { await model.trash(task) } }
        } message: { _ in Text("Navi keeps it in the trash. This app can't restore it yet, but any AI connected to Navi can.") }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var model = model
        let today = Day.string(Date())
        List(selection: $model.place) {
            row("Today", "sun.max", store.tasks.filter { ($0.dueDate ?? "9999") <= today }.count, .today)
            Section("Tasks") {
                row("All tasks", "tray.full", store.tasks.count, .all)
                row("With a reminder", "bell", store.tasks.filter { $0.remindAt != nil }.count, .reminders)
                row("No due date", "calendar.badge.minus", store.tasks.filter { $0.dueDate == nil }.count, .undated)
            }
            if !store.projects.isEmpty {
                Section("Projects") {
                    ForEach(store.projects, id: \.name) { row($0.name, "folder", $0.count, .project($0.name)) }
                    let loose = store.tasks.filter { $0.project == nil }.count
                    if loose > 0 { row("No project", "questionmark.folder", loose, .noProject) }
                }
            }
            Section { row("Notes", "note.text", 0, .notes) }
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden).background(Color.paper)
        .safeAreaInset(edge: .bottom) { SyncStatus() }
    }
    private func row(_ title: String, _ icon: String, _ count: Int, _ place: AppModel.Place) -> some View {
        Label(title, systemImage: icon).badge(count).tag(place)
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
