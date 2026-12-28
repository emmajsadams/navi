import Foundation
import Observation

/// What the window shows, and everything typed but not saved yet.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel(store: .shared)

    enum Place: Hashable { case today, all, reminders, undated, project(String), noProject, notes, memory }

    let store: Store
    var place: Place? = .today
    var search = ""
    var isSearching = false
    private(set) var taskId: String?
    private(set) var noteId: String?
    private(set) var tasks: [String: TaskEdit] = [:]
    private(set) var notes: [String: NoteEdit] = [:]
    var newTask: TaskEdit?
    var newNote: NoteEdit?
    /// The memory open in a sheet, new or not.
    var memoryEdit: MemoryEdit?
    private(set) var memoryId: String?
    /// A sheet is open, so nothing behind it should change.
    var isAdding: Bool { newTask != nil || newNote != nil || memoryEdit != nil }
    private(set) var quickAdd = TaskEdit(new: TaskDraft(dueDate: Day.string(Date())))
    /// A task waiting for a yes before it goes to the trash.
    var trashing: NaviTask?
    @ObservationIgnored weak var undoManager: UndoManager?

    /// Goes up when something in the window should be seen, in case the window is closed.
    private(set) var windowRequests = 0

    init(store: Store) { self.store = store }

    var task: TaskEdit? { taskId.flatMap { tasks[$0] } }
    var note: NoteEdit? { noteId.flatMap { notes[$0] } }
    /// The open task as the list has it, for the menu commands.
    var openTask: NaviTask? { place == .notes || place == .memory ? nil : taskId.flatMap { id in store.tasks.first { $0.id == id } } }

    func select(task id: String?) {
        tasks = tasks.filter { $0.value.isChanged || $0.key == id }
        taskId = id
        if let id, tasks[id] == nil, let task = store.tasks.first(where: { $0.id == id }) { tasks[id] = TaskEdit(task) }
    }
    func select(note id: String?) {
        notes = notes.filter { $0.value.isChanged || $0.key == id }
        noteId = id
        if let id, notes[id] == nil { notes[id] = NoteEdit(id: id) }
    }
    /// Shows the newest version of anything open that has no unsaved text.
    func tasksChanged() {
        for (id, edit) in tasks {
            if let new = store.tasks.first(where: { $0.id == id }) { edit.adopt(new) }
            else if !edit.isChanged { tasks[id] = nil }
        }
        if let taskId, tasks[taskId] == nil { self.taskId = nil }
    }
    func notesChanged() async {
        for summary in store.notes { if let edit = notes[summary.id], let note = edit.note, note.version < summary.version { await edit.load(from: store) } }
    }

    // MARK: Changing tasks

    /// Saves any edit to the task first, so finishing it can't lose what was typed. If that fails, nothing is finished.
    func complete(_ task: NaviTask) async {
        guard let latest = await saved(task) else { return }
        guard await store.attempt({ try await store.complete(latest) }) else { return }
        if let offer = store.undo, offer.task.id == task.id {
            undoManager?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { _ = Task { await model.undo(offer) } } }
            undoManager?.setActionName("Mark as Done")
        }
        tasksChanged()
    }
    func undo(_ offer: Store.Undo) async {
        undoManager?.removeAllActions(withTarget: self)
        await store.attempt { try await store.undoComplete(offer) }
        tasksChanged()
    }
    func reschedule(_ task: NaviTask, to day: String) async {
        guard let latest = await saved(task) else { return }
        await store.attempt { try await store.reschedule(latest, to: day) }
        tasksChanged()
    }
    func trash(_ task: NaviTask) async {
        guard await store.attempt({ try await store.trash(task) }) else { return }
        tasks[task.id] = nil
        tasksChanged()
    }
    private func saved(_ task: NaviTask) async -> NaviTask? {
        if let edit = tasks[task.id] {
            if edit.saving {
                while edit.saving { try? await Task.sleep(for: .milliseconds(20)) }
                if edit.isChanged { select(task: task.id); return nil } // that save failed, and says why
            } else if edit.isChanged, await edit.save(to: store) == nil { select(task: task.id); return nil }
        }
        return store.tasks.first { $0.id == task.id } ?? task
    }

    // MARK: Adding

    func startTask() {
        guard store.isConnected, !isAdding else { return }
        var draft = TaskDraft()
        if case .project(let name)? = place { draft.project = name }
        if place == .today { draft.dueDate = Day.string(Date()) }
        newTask = TaskEdit(new: draft)
    }
    func startNote() {
        guard store.isConnected, !isAdding else { return }
        newNote = NoteEdit()
    }
    func saveNewTask() async {
        guard let edit = newTask, let id = await edit.save(to: store), newTask === edit else { return }
        newTask = nil
        if place == .notes || place == .memory { place = .all }
        select(task: id)
    }
    func saveNewNote() async {
        guard let edit = newNote, let id = await edit.save(to: store), newNote === edit else { return }
        newNote = nil
        search = ""
        place = .notes
        select(note: id)
    }
    /// Returns the title that was added, or nil if it wasn't; the text then stays in the box.
    func saveQuickAdd() async -> String? {
        // After a failed try, another title is another task. Trying the first one again could rename it if it did get through.
        if let tried = quickAdd.triedTitle, tried != quickAdd.draft.trimmedTitle, !quickAdd.saving { quickAdd = Self.quickAdd(quickAdd.draft) }
        let edit = quickAdd, sent = edit.draft
        guard await edit.save(to: store) != nil, quickAdd === edit else { return nil }
        var next = TaskDraft(dueDate: sent.dueDate == nil ? nil : Day.string(Date()))
        if edit.draft.title != sent.title { next = edit.draft }
        quickAdd = Self.quickAdd(next)
        return sent.trimmedTitle
    }
    private static func quickAdd(_ draft: TaskDraft) -> TaskEdit {
        let edit = TaskEdit(new: TaskDraft())
        edit.draft = draft
        return edit
    }
    // MARK: Memory

    /// Forgotten ones are listed too, so they can be restored.
    var memory: Memory? { memoryId.flatMap { id in store.memories.flatMap { ($0.waiting + $0.kept + $0.forgotten).first { $0.id == id } } } }
    func select(memory id: String?) { memoryId = id }
    func startMemory(_ memory: Memory? = nil, isWaiting: Bool = false) {
        guard store.isConnected, !isAdding else { return }
        memoryEdit = MemoryEdit(memory, isWaiting: isWaiting)
    }
    /// Shows what was saved. `replacing` answers that the other version may go.
    func saveMemory(replacing: Bool = false) async {
        guard let edit = memoryEdit else { return }
        let before = Set(store.memories?.kept.map(\.id) ?? [])
        guard replacing ? await edit.replaceTheirs(in: store) : await edit.save(to: store), memoryEdit === edit else { return }
        memoryEdit = nil
        search = ""
        place = .memory
        memoryId = edit.memory?.id ?? store.memories?.kept.first { !before.contains($0.id) }?.id
    }

    /// Saves whatever is being edited in the window.
    func save() async {
        if memoryEdit != nil { await saveMemory() }
        else if newTask != nil { await saveNewTask() }
        else if newNote != nil { await saveNewNote() }
        else if place == .notes { _ = await note?.save(to: store) }
        else if place == .memory { return }
        else { _ = await task?.save(to: store) }
    }
    var canSave: Bool {
        if let memoryEdit { return memoryEdit.canSave }
        if let newTask { return newTask.canSave }
        if let newNote { return newNote.canSave }
        return place == .notes ? note?.canSave == true : place != .memory && task?.canSave == true
    }

    func disconnect() {
        store.disconnect()
        taskId = nil; noteId = nil; tasks = [:]; notes = [:]; newTask = nil; newNote = nil; memoryEdit = nil; memoryId = nil; trashing = nil; search = ""; place = .today
        undoManager?.removeAllActions(withTarget: self)
        quickAdd = TaskEdit(new: TaskDraft(dueDate: Day.string(Date())))
    }

    // MARK: Unsaved text

    var unsavedCount: Int {
        tasks.values.filter(\.isChanged).count + notes.values.filter(\.isChanged).count
            + (newTask?.isChanged == true ? 1 : 0) + (newNote?.isChanged == true ? 1 : 0) + (memoryEdit?.isChanged == true ? 1 : 0) + (quickAdd.draft.trimmedTitle.isEmpty ? 0 : 1)
    }
    /// Opens something with unsaved text. Text in the menu bar's box is reached from the menu bar.
    func showUnsaved() {
        if isAdding { windowRequests += 1; return }
        search = ""
        if let id = tasks.first(where: { $0.value.isChanged })?.key {
            if place == .notes || place == .memory || place == nil { place = .all }
            select(task: id); windowRequests += 1
        } else if let id = notes.first(where: { $0.value.isChanged })?.key { place = .notes; select(note: id); windowRequests += 1 }
    }

    /// Opens the task whose notification was clicked. Waits for a sync if the task isn't here yet.
    func showOpened() {
        guard let id = store.openedTask, !isAdding, store.tasks.contains(where: { $0.id == id }) else { return }
        store.openedTask = nil
        search = ""; place = .all
        select(task: id)
    }

    /// Each Navi has its own tokens, so the command to cancel one depends on where this Mac is connected.
    static func disconnectMessage(_ connection: Connection?) -> String {
        let message = "This removes the saved tasks, reminders and access token from this Mac, and anything typed but not saved. Your data in Navi stays."
        guard let connection else { return message }
        let command = connection.url.host() == URL(string: Connection.hosted)?.host() ? "pnpm navi:hosted token prod revoke mac" : "pnpm navi:token revoke mac"
        return message + " To cancel the token itself, run \(command) in the Navi folder."
    }
    /// Finds the address and token in whatever the token command printed. A token on its own is for the hosted Navi; one
    /// that came with anything else needs a good address there too, so it is never sent to the wrong server.
    static func connection(in text: String) -> Connection? {
        if let alone = Connection(address: Connection.hosted, token: text) { return alone }
        guard let address = text.firstMatch(of: /https:\/\/[^\s"']+\/mcp\b/), let token = text.firstMatch(of: /navi_[A-Za-z0-9_-]{43}/) else { return nil }
        return Connection(address: String(address.output), token: String(token.output))
    }
}
