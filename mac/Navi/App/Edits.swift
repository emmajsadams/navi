import Foundation
import Observation

/// The fields that were changed both here and somewhere else, for the person to choose between.
struct Clash {
    let fields: [String]
    let message: String
    /// What is typed here, with the other version of those fields.
    let theirs: TaskDraft

    /// Joins what is typed here with a newer version. `mine` keeps every change made here.
    static func merge(typed: TaskDraft, from old: NaviTask, onto new: NaviTask) -> (mine: TaskDraft, clash: Clash?) {
        var mine = typed.rebased(from: old, onto: new)
        // The due date was removed there. A new date or repeat from here still needs both.
        if new.dueDate == nil, old.dueDate != nil, typed.dueDate != nil, typed.dueDate != old.dueDate || typed.recurrence != old.recurrence {
            mine.dueDate = typed.dueDate; mine.recurrence = typed.recurrence
        }
        return (mine, Clash(mine: mine, before: TaskDraft(old), new: TaskDraft(new)))
    }

    private init?(mine: TaskDraft, before: TaskDraft, new: TaskDraft) {
        var fields: [String] = [], other: [String] = [], theirs = mine
        func add(_ name: String, _ value: String?) {
            let text = value ?? "None"
            fields.append(name)
            other.append("\(name.prefix(1).uppercased() + name.dropFirst()): \(text.count > 400 ? text.prefix(400) + "…" : text[...])")
        }
        func compare<T: Equatable>(_ name: String, _ field: WritableKeyPath<TaskDraft, T>, _ words: (T) -> String?) {
            let value = new[keyPath: field]
            guard mine[keyPath: field] != before[keyPath: field], value != before[keyPath: field], value != mine[keyPath: field] else { return }
            add(name, words(value))
            theirs[keyPath: field] = value
        }
        compare("title", \.title) { $0 }
        compare("details", \.description) { $0.isEmpty ? nil : $0 }
        compare("due date", \.dueDate) { $0.map { Day.label($0) } }
        compare("repeats", \.recurrence) { $0?.label }
        compare("reminder", \.remindAt) { $0.map { Day.reminderLabel($0, dueDate: nil, today: Day.string(Date())) } }
        compare("priority", \.priority) { TaskForm.priorities[$0] }
        compare("project", \.project) { $0.isEmpty ? nil : $0 }
        // A repeat needs a due date, so if one side removed the date and the other changed either, the two go together.
        func changed(_ draft: TaskDraft) -> Bool { draft.dueDate != before.dueDate || draft.recurrence != before.recurrence }
        if before.dueDate != nil, (mine.dueDate == nil) != (new.dueDate == nil), changed(mine), changed(new) {
            if !fields.contains("due date") { add("due date", new.dueDate.map { Day.label($0) }) }
            if !fields.contains("repeats"), mine.recurrence != new.recurrence { add("repeats", new.recurrence?.label) }
            theirs.dueDate = new.dueDate; theirs.recurrence = new.recurrence
        }
        if fields.isEmpty { return nil }
        self.fields = fields; self.theirs = theirs
        message = "Nothing has been saved. The other version has:\n\n\(other.joined(separator: "\n"))\n\nIf you keep yours, saving again replaces it."
    }
}

/// A task being added or edited. It lives outside the views, so moving to another task or closing the window loses nothing.
@MainActor @Observable
final class TaskEdit: Identifiable {
    /// The version being edited, or nil for a new task.
    private(set) var task: NaviTask?
    var draft: TaskDraft
    private(set) var original: TaskDraft
    private(set) var saving = false
    var problem: String?
    /// Set when the same field was changed here and somewhere else.
    var clash: Clash?
    // Kept across retries, so trying again never adds the task twice.
    private var requestId = UUID().uuidString
    private(set) var triedTitle: String?

    init(_ task: NaviTask) { self.task = task; draft = TaskDraft(task); original = TaskDraft(task) }
    init(new draft: TaskDraft) { self.draft = draft; self.original = draft }

    var isChanged: Bool { draft != original }
    /// Not while a clash waits for an answer: saving then would replace the other version unasked.
    var canSave: Bool { !saving && isChanged && clash == nil && !draft.trimmedTitle.isEmpty }

    func revert() { draft = original; problem = nil; clash = nil }
    func useTheirs() { if let clash { draft = clash.theirs; self.clash = nil } }

    /// Takes the newest version, unless there is something typed here that it would replace.
    func adopt(_ new: NaviTask) {
        if !isChanged, !saving, new != task { show(new) }
    }
    private func show(_ new: NaviTask) { task = new; original = TaskDraft(new); draft = original }

    /// Returns the saved task's id, or nil if nothing was saved. `problem` then says why.
    func save(to store: Store) async -> String? {
        if draft.trimmedTitle.isEmpty { problem = "Give the task a title first."; return nil }
        guard canSave else { return nil }
        saving = true
        defer { saving = false }
        problem = nil
        var id = task?.id
        let saved = await store.attempt(report: { self.problem = $0 }) {
            if let task { try await saveEdit(of: task, to: store) } else {
                let retry = triedTitle != nil
                triedTitle = draft.trimmedTitle
                id = try await store.create(draft, requestId: requestId, isRetry: retry)
            }
        }
        return saved ? id : nil
    }
    private func saveEdit(of old: NaviTask, to store: Store) async throws {
        do { try await store.save(draft, to: old) } catch NaviError.conflict {
            await store.refresh()
            guard let new = store.tasks.first(where: { $0.id == old.id }) else { throw NaviError.rejected("This task was finished or deleted somewhere else, so your changes can't be saved.") }
            guard new.version != old.version else { throw NaviError.unreachable }
            let merged = Clash.merge(typed: draft, from: old, onto: new)
            show(new)
            draft = merged.mine
            clash = merged.clash
            if clash != nil { throw CancellationError() }
            throw NaviError.rejected("This task was also changed somewhere else. Your edits are still here, with the other changes added. Check it, then save again.")
        }
        if let new = store.tasks.first(where: { $0.id == old.id }) { show(new) }
    }
}

/// A note being read or edited.
@MainActor @Observable
final class NoteEdit: Identifiable {
    /// The version on screen, or nil for a new note or one still loading.
    private(set) var note: Note?
    let id: String?
    var title = ""
    var text = ""
    var isEditing: Bool
    private(set) var saving = false
    /// The version someone else saved while this one was being edited.
    var theirs: Note?
    var problem: String?
    private var requestId = UUID().uuidString
    private var tried = false

    init() { id = nil; isEditing = true }
    init(id: String) { self.id = id; isEditing = false }

    var isChanged: Bool { title != (note?.title ?? "") || text != (note?.body ?? "") }
    var canSave: Bool { !saving && isChanged && !title.trimmingCharacters(in: .whitespaces).isEmpty }

    private func show(_ new: Note) { note = new; title = new.title; text = new.body; theirs = nil; problem = nil }
    func revert() { title = note?.title ?? ""; text = note?.body ?? ""; isEditing = false }

    func load(from store: Store) async {
        guard let id else { return }
        do {
            let latest = try await store.note(id)
            if !isChanged, !saving { show(latest) }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    /// Returns the saved note's id, or nil if nothing was saved. `problem` or `theirs` then says why.
    func save(to store: Store) async -> String? {
        if title.trimmingCharacters(in: .whitespaces).isEmpty { problem = "Give the note a title first."; return nil }
        guard canSave else { return nil }
        saving = true
        defer { saving = false }
        var id = id
        let saved = await store.attempt(report: { self.problem = $0 }) {
            if let note {
                do { show(try await store.saveNote(note, title: title, body: text)) }
                catch NaviError.conflict { theirs = try await store.note(note.id); throw CancellationError() }
            } else {
                let retry = tried
                tried = true
                id = try await store.createNote(title: title, body: text, requestId: requestId, isRetry: retry)
            }
        }
        if saved { isEditing = false }
        return saved ? id : nil
    }
    func useTheirs() { if let theirs { show(theirs); isEditing = false } }
    /// Saves over the other version, once the person has said so.
    func replaceTheirs(in store: Store) async {
        guard let latest = theirs else { return }
        note = latest; theirs = nil
        if isChanged { _ = await save(to: store) } else { isEditing = false }
    }
}
