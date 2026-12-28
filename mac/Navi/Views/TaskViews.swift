import SwiftUI

/// One screen of tasks: Today, a project, or search results.
struct TaskList: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @State private var showAllOverdue = false
    @FocusState private var focused: Bool

    private struct Group: Identifiable { var title: String; var tasks: [NaviTask]; var showsDue = true; var id: String { title } }

    var body: some View {
        let groups = groups, shown = groups.flatMap(\.tasks).map(\.id)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 7) {
                            if !group.title.isEmpty { SectionTitle(group.title) }
                            PanelBox {
                                if group.tasks.isEmpty { Text(empty).foregroundStyle(Color.inkQuiet).padding(14) }
                                ForEach(Array(group.tasks.enumerated()), id: \.element.id) { n, task in
                                    if n > 0 { Hairline().padding(.leading, 42) }
                                    TaskRow(task: task, showsDue: group.showsDue, listFocused: focused).id(task.id)
                                }
                            }
                            if group.title.hasPrefix("Overdue"), overdue.count > 5 {
                                Button(showAllOverdue ? "Show fewer" : "Show all \(overdue.count)") { showAllOverdue.toggle() }.buttonStyle(.plain).foregroundStyle(Color.accent).padding(.leading, 4)
                            }
                        }
                    }
                }.padding(16)
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.downArrow) { move(1, in: shown, scroll) }
            .onKeyPress(.upArrow) { move(-1, in: shown, scroll) }
            .onDeleteCommand { model.trashing = model.openTask }
            .onChange(of: model.taskId) { if let id = model.taskId, shown.contains(id) { focused = true } }
        }
        .safeAreaInset(edge: .bottom) { UndoBar() }
        .navigationTitle(title)
    }

    private func move(_ step: Int, in shown: [String], _ scroll: ScrollViewProxy) -> KeyPress.Result {
        guard !shown.isEmpty else { return .ignored }
        let at = model.taskId.flatMap { shown.firstIndex(of: $0) }
        let next = at.map { min(max($0 + step, 0), shown.count - 1) } ?? (step > 0 ? 0 : shown.count - 1)
        model.select(task: shown[next])
        scroll.scrollTo(shown[next])
        return .handled
    }

    private var words: [Substring] { model.search.split(separator: " ") }
    private var overdue: [NaviTask] { let today = Day.string(Date()); return store.tasks.filter { ($0.dueDate ?? "9999") < today }.sorted(by: NaviTask.urgentFirst) }
    private var title: String {
        if !words.isEmpty { return "Search" }
        return switch model.place {
        case .today, .notes, .memory, nil: "Today"
        case .all: "Tasks"
        case .reminders: "With a reminder"
        case .undated: "No due date"
        case .project(let name): name
        case .noProject: "No project"
        }
    }
    private var empty: String { !words.isEmpty ? "No open task matches “\(model.search)”." : model.place == .today ? "Nothing due today" : "No open tasks" }

    private var groups: [Group] {
        let words = words
        if !words.isEmpty {
            return [Group(title: "", tasks: store.tasks.filter { t in words.allSatisfy { "\(t.title) \(t.description) \(t.project ?? "") \(t.labels.joined(separator: " "))".localizedStandardContains($0) } }.sorted(by: NaviTask.dueFirst))]
        }
        func one(_ include: (NaviTask) -> Bool) -> [Group] { [Group(title: "", tasks: store.tasks.filter(include).sorted(by: NaviTask.dueFirst))] }
        switch model.place {
        case .all: return one { _ in true }
        case .reminders: return one { $0.remindAt != nil }
        case .undated: return one { $0.dueDate == nil }
        case .project(let name): return one { $0.project == name }
        case .noProject: return one { $0.project == nil }
        case .today, .notes, .memory, nil:
            let today = Day.string(Date()), week = Day.add(7, to: today), overdue = overdue
            var out = [Group(title: "Due today", tasks: store.tasks.filter { $0.dueDate == today }.sorted(by: NaviTask.urgentFirst), showsDue: false)]
            if !overdue.isEmpty { out.append(Group(title: "Overdue (\(overdue.count))", tasks: showAllOverdue ? overdue : Array(overdue.prefix(5)))) }
            let next = store.tasks.filter { ($0.dueDate ?? "") > today && $0.dueDate! <= week }.sorted(by: NaviTask.dueFirst)
            if !next.isEmpty { out.append(Group(title: "Next 7 days", tasks: next)) }
            return out
        }
    }
}

private struct TaskRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    let task: NaviTask
    let showsDue: Bool
    let listFocused: Bool
    @State private var working = false

    var body: some View {
        let today = Day.string(Date()), late = (task.dueDate ?? "9999") < today, selected = model.taskId == task.id
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { run { await model.complete(task) } } label: {
                Image(systemName: working ? "circle.dotted" : "circle").font(.title3).foregroundStyle(late ? Color.overdue : .accent).frame(width: 22, height: 22).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(working).accessibilityLabel("Complete \(task.title)").help("Mark as done")
            Button { model.select(task: task.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.title).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                        if model.tasks[task.id]?.isChanged == true { Text("Not saved").font(.caption).foregroundStyle(Color.accent) }
                    }
                    details(today)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel(([task.title] + (late ? ["Overdue"] : []) + parts(today).map(\.text)).joined(separator: ", ")).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("task-\(task.id)")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(selected ? Color.selected : .clear)
        .modifier(KeyboardHere(on: selected && listFocused))
        .contextMenu {
            Button("Mark as Done") { run { await model.complete(task) } }
            Button("Move to Tomorrow") { run { await model.reschedule(task, to: Day.add(1, to: today)) } }
            Divider()
            Button("Move to Trash…") { model.trashing = task }
        }
    }
    private func run(_ change: @escaping () async -> Void) {
        guard !working else { return }
        working = true
        Task { await change(); working = false }
    }

    /// Icon and text pairs joined into one Text, so they wrap at any width.
    @ViewBuilder private func details(_ today: String) -> some View {
        let parts = parts(today)
        if !parts.isEmpty {
            parts.enumerated().reduce(Text("")) { line, part in
                line + Text(part.offset == 0 ? "" : "   ") + (Text(Image(systemName: part.element.icon)) + Text("\u{00A0}\(part.element.text)")).foregroundStyle(part.element.color)
            }.font(.caption).multilineTextAlignment(.leading)
        }
    }
    private func parts(_ today: String) -> [(icon: String, text: String, color: Color)] {
        var out: [(icon: String, text: String, color: Color)] = []
        func add(_ icon: String, _ text: String, _ color: Color = .inkQuiet) { out.append((icon, text, color)) }
        if showsDue, let due = task.dueDate { add("calendar", Day.label(due, today: today), due < today ? .overdue : .inkQuiet) }
        if let remind = task.remindAt { add("bell", Day.reminderLabel(remind, dueDate: task.dueDate, today: today)) }
        if let repeats = task.recurrence { add("repeat", repeats.label) }
        if let name = TaskForm.priorities[task.priority], task.priority < 4 { add("flag", name) }
        if let parent = task.parentId.flatMap({ id in store.tasks.first { $0.id == id } }) { add("arrow.turn.down.right", parent.title) }
        if let project = task.project { add("folder", project) }
        return out
    }
}

private struct UndoBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    var body: some View {
        if let undo = store.undo {
            HStack {
                Text(undo.task.recurrence == nil ? "Done: \(undo.task.title)" : "Done until next time: \(undo.task.title)").lineLimit(1)
                Spacer()
                Button("Undo") { Task { await model.undo(undo) } }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Color.accent)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.panel, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.line) }
            .padding(12)
        }
    }
}

// MARK: Editing

struct TaskDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @Bindable var edit: TaskEdit

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { TaskForm(edit: edit).padding(20).frame(maxWidth: 640).frame(maxWidth: .infinity) }
            if edit.isChanged {
                Hairline()
                HStack {
                    Text("Not saved").foregroundStyle(Color.inkQuiet)
                    Spacer()
                    Button("Undo Changes") { edit.revert(); model.tasksChanged() }.disabled(edit.saving)
                    if edit.saving { ProgressView().controlSize(.small) }
                    Button("Save") { Task { _ = await edit.save(to: store) } }.mainButton(!store.needsSignIn).disabled(!edit.canSave)
                }.padding(12).background(Color.panel)
            }
        }
        .modifier(FailureAlert(text: $edit.problem))
        .alert("This task was also changed somewhere else", isPresented: Binding { edit.clash != nil } set: { _ in }, presenting: edit.clash) { _ in
            Button("Use the other version") { edit.useTheirs() }
            Button("Keep mine", role: .cancel) { edit.clash = nil }
        } message: { Text($0.message) }
    }
}

struct NewTaskSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var edit: TaskEdit
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New task").font(.title2.bold())
            TaskForm(edit: edit)
            SignInAgain()
            HStack {
                Spacer()
                Button("Cancel") { if edit.isChanged { confirmDiscard = true } else { model.newTask = nil } }.keyboardShortcut(.cancelAction).disabled(edit.saving)
                if edit.saving { ProgressView().controlSize(.small) }
                Button("Save") { Task { await model.saveNewTask() } }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction).disabled(!edit.canSave)
            }
        }
        .padding(20).frame(width: 480).background(Color.paper).foregroundStyle(Color.ink)
        .interactiveDismissDisabled()
        .confirmationDialog("Discard this task?", isPresented: $confirmDiscard) { Button("Discard", role: .destructive) { model.newTask = nil } }
        .modifier(FailureAlert(text: $edit.problem))
    }
}

struct TaskForm: View {
    @Environment(Store.self) private var store
    @Bindable var edit: TaskEdit
    @FocusState private var titleFocused: Bool

    static let priorities = [1: "Urgent", 2: "High", 3: "Medium", 4: "None"]
    private static let repeats: [Recurrence] = [.init(every: 1, unit: "day"), .init(every: 1, unit: "weekday"), .init(every: 1, unit: "week"), .init(every: 2, unit: "week"), .init(every: 1, unit: "month")]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelBox {
                TextField("What needs doing?", text: $edit.draft.title, axis: .vertical).textFieldStyle(.plain).font(.title3.weight(.medium)).focused($titleFocused).padding(12).accessibilityIdentifier("title")
                Hairline()
                TextEditor(text: $edit.draft.description).font(.body).scrollContentBackground(.hidden).scrollIndicators(.never).frame(minHeight: 72, maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 7).padding(.vertical, 10).accessibilityLabel("Details")
                    .overlay(alignment: .topLeading) { if edit.draft.description.isEmpty { Text("Details").foregroundStyle(Color.inkQuiet).padding(12).allowsHitTesting(false).accessibilityHidden(true) } }
            }
            PanelBox {
                row("Due date", "calendar") {
                    if edit.draft.dueDate != nil { DatePicker("Due", selection: date(edit.draft.dueDate) { edit.draft.setDue(Day.string($0)) }, displayedComponents: .date) }
                    toggle("Due date", Binding { edit.draft.dueDate != nil } set: { edit.draft.setDue($0 ? Day.string(Date()) : nil) })
                }
                if edit.draft.dueDate != nil {
                    Hairline()
                    row("Repeats", "repeat") {
                        Picker("Repeats", selection: $edit.draft.recurrence) {
                            Text("Never").tag(Recurrence?.none)
                            ForEach(Self.repeats + (edit.original.recurrence.map { Self.repeats.contains($0) ? [] : [$0] } ?? []), id: \.self) { Text($0.label).tag(Recurrence?.some($0)) }
                        }.fixedSize()
                    }
                }
                Hairline()
                row("Remind me", "bell") {
                    if edit.draft.remindAt != nil { DatePicker("When", selection: date(edit.draft.remindAt) { edit.draft.remindAt = Day.stamp($0) }) }
                    toggle("Remind me", Binding { edit.draft.remindAt != nil } set: { edit.draft.remindAt = $0 ? suggestedReminder : nil })
                }
                if let remind = edit.draft.remindAt, remind <= Day.stamp(Date()) { Text("This time has already passed.").font(.caption).foregroundStyle(Color.overdue).padding(.horizontal, 12).padding(.bottom, 10) }
            }
            PanelBox {
                row("Priority", "flag") {
                    Picker("Priority", selection: $edit.draft.priority) { ForEach(1...4, id: \.self) { Text(Self.priorities[$0]!).tag($0) } }.fixedSize()
                }
                Hairline()
                row("Project", "folder") {
                    TextField("None", text: $edit.draft.project).textFieldStyle(.plain).multilineTextAlignment(.trailing).accessibilityLabel("Project")
                    Menu("Choose project", systemImage: "chevron.up.chevron.down") {
                        Button("None") { edit.draft.project = "" }
                        ForEach(store.projects, id: \.name) { p in Button(p.name) { edit.draft.project = p.name } }
                    }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                if let labels = edit.task?.labels, !labels.isEmpty {
                    Hairline()
                    row("Labels", "tag") { Text(labels.joined(separator: ", ")).foregroundStyle(Color.inkQuiet) }
                }
            }
        }
        .labelsHidden().disabled(edit.saving)
        .onAppear { if edit.task == nil { titleFocused = true } }
    }

    private func row(_ title: String, _ icon: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.inkQuiet).frame(width: 18).accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 12)
            control()
        }.padding(.horizontal, 12).frame(minHeight: 40)
    }
    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View { Toggle(title, isOn: value).toggleStyle(.switch).controlSize(.small) }
    private var suggestedReminder: String {
        let now = Date(), today = Day.string(now)
        if let due = edit.draft.dueDate, due > today { return due + "T09:00" }
        return Day.stamp(Day.calendar().dateInterval(of: .hour, for: now)!.end)
    }
    private func date(_ value: String?, set: @escaping (Date) -> Void) -> Binding<Date> { Binding { value.flatMap { Day.date($0) } ?? Date() } set: { set($0) } }
}
