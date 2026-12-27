import SwiftUI

struct TodayView: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Group {
                if let snapshot = store.snapshot, snapshot.isConnected { list(snapshot) }
                else if store.isRefreshing { ProgressView("Asking your iPhone…").foregroundStyle(.secondaryText) }
                else { ConnectView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.background.ignoresSafeArea())
            .navigationTitle("Today")
        }
        .alert("That didn't work", isPresented: Binding { store.failure != nil } set: { if !$0 { store.failure = nil } }, presenting: store.failure) { _ in
            Button("OK") {}
        } message: { Text($0) }
    }

    private func list(_ snapshot: WatchSnapshot) -> some View {
        let due = store.due
        return List {
            if let problem = store.problem {
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem)
                    if let at = snapshot.lastSync { Text("Showing tasks from \(at.formatted(.relative(presentation: .named))).").foregroundStyle(.secondaryText) }
                }.font(.footnote).listRowBackground(Color.clear)
            }
            ForEach(store.unsent) { UnsentRow(new: $0) }
            Section {
                if due.today.isEmpty { Text("Nothing due today").foregroundStyle(.secondaryText).panel() }
                ForEach(due.today) { TaskRow(task: $0, today: store.today) }
            }
            if !due.overdue.isEmpty {
                Section("Overdue (\(due.overdue.count))") { ForEach(due.overdue) { TaskRow(task: $0, today: store.today) } }
            }
            if store.memoriesWaiting > 0 {
                Section { NavigationLink { MemoryView() } label: { Label("\(store.memoriesWaiting) \(store.memoriesWaiting == 1 ? "memory" : "memories") to check", systemImage: "brain").foregroundStyle(.primaryText) }.panel() }
            }
            if due.leftOut > 0 { Text("\(due.leftOut) more on your iPhone").font(.footnote).foregroundStyle(.secondaryText).listRowBackground(Color.clear) }
        }
        .scrollContentBackground(.hidden)
        .animation(.default, value: snapshot.tasks)
        .animation(.default, value: store.unsent)
        .safeAreaInset(edge: .bottom) { if let undo = store.undo { UndoBar(undo: undo) } }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AddButton() } }
    }
}

/// Opens the watch's own text screen, which takes dictation, typing and scribble.
private struct AddButton: View {
    @Environment(WatchStore.self) private var store
    var body: some View {
        TextFieldLink(prompt: Text("New task for today")) {
            Image(systemName: "plus").fontWeight(.semibold).foregroundStyle(Color.background)
        } onSubmit: { text in Task { await store.add(text) } }
            .buttonStyle(.borderedProminent).tint(.accentColor).buttonBorderShape(.circle)
            .accessibilityLabel("Add task")
    }
}

private struct TaskRow: View {
    @Environment(WatchStore.self) private var store
    let task: NaviTask, today: String
    @State private var isWorking = false

    var body: some View {
        let isOverdue = (task.dueDate ?? "9999") < today
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // Only the checkbox, not the whole row, so brushing the screen doesn't finish a task.
            Button {
                isWorking = true
                Task { await store.attempt { try await store.complete(task) }; isWorking = false }
            } label: {
                Image(systemName: isWorking ? "circle.dotted" : "circle").font(.title3).foregroundStyle(isOverdue ? .overdue : .secondaryText)
                    .frame(width: 40).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(isWorking).accessibilityLabel("Complete \(task.title)")
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).foregroundStyle(.primaryText)
                let details = details
                if isOverdue || !details.isEmpty {
                    (Text(isOverdue ? Day.label(task.dueDate!, today: today) : "").foregroundStyle(.overdue)
                        + Text((isOverdue && !details.isEmpty ? Self.dot : "") + details.joined(separator: Self.dot)).foregroundStyle(.secondaryText)).font(.footnote)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).accessibilityElement(children: .combine)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 8)).panel()
    }
    private static let dot = "\u{00A0}· " // stays at the end of a line, never the start of the next

    private var details: [String] {
        [task.remindAt.map { Day.reminderLabel($0, dueDate: task.dueDate, today: today) }, task.recurrence?.label, task.project].compactMap { $0 }
    }
}

/// A new task on its way, or one that didn't get there.
private struct UnsentRow: View {
    @Environment(WatchStore.self) private var store
    let new: WatchStore.NewTask
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(new.title).foregroundStyle(.primaryText)
            Text(new.problem == nil ? "Adding…" : new.isUnsure ? "May not have been added" : "Not added").font(.footnote).foregroundStyle(new.problem == nil ? .secondaryText : .overdue)
            if new.problem != nil {
                HStack {
                    Button("Try again") { Task { await store.retry(new) } }.foregroundStyle(.tint)
                    Spacer()
                    Button("Discard") { store.discard(new) }.foregroundStyle(.secondaryText)
                }.buttonStyle(.plain).font(.footnote.weight(.semibold)).frame(minHeight: 32)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).panel()
    }
}

private struct UndoBar: View {
    @Environment(WatchStore.self) private var store
    let undo: WatchStore.Undo
    var body: some View {
        HStack {
            Text(undo.task.recurrence == nil ? "Done" : "Done until next time").font(.footnote).foregroundStyle(.primaryText)
            Spacer()
            Button("Undo") { Task { await store.attempt { try await store.undoComplete(undo) } } }
                .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(.tint)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).background(.selected, in: .capsule)
    }
}

private struct ConnectView: View {
    @Environment(WatchStore.self) private var store
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Connect on your iPhone").font(.headline).foregroundStyle(.primaryText)
                Text("Open Navi on your iPhone and connect it there. Your tasks then show up here.").foregroundStyle(.secondaryText)
                if let problem = store.problem { Text(problem).font(.footnote).foregroundStyle(.overdue) }
                Button("Try again") { Task { await store.refresh() } }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
        }
    }
}

extension View {
    func panel() -> some View { listRowBackground(RoundedRectangle(cornerRadius: 12).fill(Color.panel)) }
}
