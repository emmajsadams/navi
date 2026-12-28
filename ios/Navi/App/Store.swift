import AuthenticationServices
import Observation
import SwiftUI

@MainActor @Observable
final class Store {
    static let shared = Store()

    private(set) var tasks: [NaviTask] = []
    private(set) var notes: [NoteSummary] = []
    private(set) var notesTotal = 0
    /// False until this session has loaded them, so an empty list isn't taken for having none.
    private(set) var notesLoaded = false
    private(set) var lastSync: Date?
    private(set) var connection: Connection?
    private(set) var reminderCount = 0
    /// Set when showing saved data because the last refresh failed.
    private(set) var syncProblem: String?
    private(set) var notesProblem: String?
    /// Nil until they have loaded once. Never saved on this device.
    private(set) var memories: Memories?
    private(set) var memoriesProblem: String?
    /// The session has ended. What was saved stays readable.
    private(set) var needsSignIn = false
    /// One at a time: the button can be on screen twice, and a session nobody ends up using would stay open.
    private(set) var isSigningIn = false
    private var isSigningOut = false
    /// A change that did not go through. Shown as an alert.
    var failure: String?
    /// The task as it was before completing it, and the version completing gave it.
    struct Undo: Equatable { var task: NaviTask; var version: Int }
    private(set) var undo: Undo?
    /// A task to show because its notification was tapped.
    var openedTask: String?
    /// How many forms with unsaved text are open.
    var editors: Set<UUID> = []
    var isEditing: Bool { !editors.isEmpty }

    let isDemo: Bool
    /// Called when the tasks, the waiting memories or the connection change, to tell the watch.
    var onChange: (() -> Void)?
    private var api: NaviAPI?
    private let network: () -> URLSessionConfiguration // tests answer in Navi's place
    private var writes = 0
    private var noteSearch = ""
    private var memoryLoads = 0
    private var memoryShown = 0 // answers to this load and older ones are out of date
    private var session = 0 // changes on connect and disconnect, so replies from an old connection are ignored
    private var refusals = 0 // times Navi said the session has ended
    private var refreshing: Task<Void, Error>?

    var isConnected: Bool { api != nil }

    init(api: NaviAPI) { network = { .ephemeral }; isDemo = true; self.api = api }
    init(network: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        self.network = network
        isDemo = CommandLine.arguments.contains("-demo")
        if isDemo { api = DemoAPI(); return }
        connection = Keychain.load()
        api = connection.map { LiveAPI($0, configuration: network()) }
        if api != nil, let cache = Cache.load() { tasks = cache.tasks; lastSync = cache.at }
    }

    // MARK: Connection

    /// Saves the connection only after it has worked once.
    func connect(_ new: Connection) async throws {
        if isDemo { throw NaviError.rejected("This is sample data. Open Navi normally to sign in.") }
        let candidate = LiveAPI(new, configuration: network())
        let found = try await candidate.openTasks()
        try Keychain.save(new)
        Notifications.shared.clear()
        writes += 1; session += 1
        connection = new; api = candidate; tasks = found; notes = []; notesTotal = 0; notesLoaded = false; undo = nil; syncProblem = nil; notesProblem = nil; memories = nil; memoriesProblem = nil; needsSignIn = false
        await saved(at: Date())
        askAboutReminders()
        async let memories: Void = loadMemories()
        await loadNotes() // the list may be on screen, if the session had ended
        await memories
    }
    /// Doesn't wait: on a Mac the question can stay unanswered for good. The system asks only once.
    func askAboutReminders() { if isConnected { Task { await Notifications.shared.requestAccess(); await syncReminders() } } }
    /// Signs in with the account. `browser` shows a page and answers with the address it ends on.
    func signIn(through browser: (URL) async throws -> URL) async throws {
        guard !isSigningIn, !isSigningOut else { throw CancellationError() }
        isSigningIn = true
        defer { isSigningIn = false }
        if isDemo { session += 1; api = DemoAPI(); return await refresh() } // sample data has no account to ask for
        let signIn = SignIn()
        let new = try await signIn.connection(code: signIn.code(from: try await browser(signIn.page)), configuration: network())
        do { try await connect(new) } catch { _ = await SignIn.end(new, configuration: network()); throw error } // or nobody would have it, but it would still work
    }
    /// Shows the page in Apple's own sheet. On a Mac that is the browser, in a private window if it has them for this.
    func signIn(with browser: WebAuthenticationSession) async throws {
        try await signIn { page in
            do { return try await browser.authenticate(using: page, callbackURLScheme: SignIn.scheme, preferredBrowserSession: .ephemeral) }
            catch ASWebAuthenticationSessionError.canceledLogin { throw SignIn.cancelled }
        }
    }
    /// Ends the session, then forgets everything here. Works without a connection too, and then says what is left.
    /// False if nothing was forgotten, because a sign-in or another sign-out was under way.
    @discardableResult
    func signOut() async -> Bool {
        guard !isSigningOut else { return false }
        guard !isSigningIn else { failure = "A sign-in is still open. Finish or cancel it, then sign out."; return false } // the new session would be forgotten here but still work
        isSigningOut = true
        defer { isSigningOut = false }
        let ended = if let connection { await SignIn.end(connection, configuration: network()) } else { true }
        disconnect()
        if !ended { failure = [failure, SignIn.leftOpen].compactMap { $0 }.joined(separator: "\n\n") }
        return true
    }
    func disconnect() {
        // Sample data must not remove the real connection of a Navi on the same device.
        if !isDemo {
            if !Keychain.clear() { failure = Keychain.stuck }
            Cache.clear(); Notifications.shared.clear()
        }
        noteSearch = ""
        writes += 1; session += 1
        connection = nil; api = nil; tasks = []; notes = []; notesTotal = 0; notesLoaded = false; lastSync = nil; syncProblem = nil; notesProblem = nil; memories = nil; memoriesProblem = nil; undo = nil; openedTask = nil; reminderCount = 0; needsSignIn = false
        onChange?()
    }
    /// Schedules from the tasks already on the phone, for when Navi can't be reached.
    func syncReminders() async { if isConnected { reminderCount = await Notifications.shared.sync(tasks) } }

    // MARK: Reading

    func refresh() async {
        guard isConnected else { return }
        async let memories: Void = loadMemories()
        do { try await reload() } catch is CancellationError {} catch { if isConnected { syncProblem = error.localizedDescription } }
        await memories
    }
    private func reload() async throws {
        if let refreshing { return try await refreshing.value }
        // Its own task, so leaving a screen mid-pull does not cancel a sync other screens are waiting on.
        let work = Task { [self] in
            defer { refreshing = nil }
            while true {
                guard let api else { throw NaviError.notConnected }
                let before = writes, started = session, refused = refusals
                let found: [NaviTask]
                do { found = try await api.openTasks() } catch {
                    guard started == session else { continue } // an old session's problem says nothing about the new one
                    if error as? NaviError == .unauthorized { needsSignIn = true }
                    throw error
                }
                let isCurrent = refused == refusals // if not, the session ended after these were read
                if isCurrent { needsSignIn = false }
                // A change made while this was loading would be overwritten by older data, so load again.
                guard before == writes else { continue }
                tasks = found
                if isCurrent { syncProblem = nil }
                if let id = openedTask, !found.contains(where: { $0.id == id }) { openedTask = nil }
                await saved(at: Date())
                return
            }
        }
        refreshing = work
        try await work.value
    }
    private func saved(at date: Date) async {
        guard isConnected else { return }
        lastSync = date
        if !isDemo { Cache(tasks: tasks, at: date).save() }
        onChange?()
        reminderCount = await Notifications.shared.sync(tasks)
    }

    /// Leave out `matching` to load the same search again.
    func loadNotes(matching search: String? = nil) async {
        guard let api else { return }
        if let search { noteSearch = search }
        let text = noteSearch
        let started = session
        var arguments: [String: JSONValue] = ["limit": .int(100)]
        if !text.isEmpty { arguments["text"] = .string(text) }
        do {
            let page = try await api.call("find_notes", arguments, as: NotePage.self)
            guard !Task.isCancelled, started == session, text == noteSearch else { return }
            notes = page.notes; notesTotal = page.total; notesProblem = nil; notesLoaded = true
        } catch is CancellationError {} catch { if started == session, text == noteSearch { notesProblem = error.localizedDescription } }
    }
    func note(_ id: String) async throws -> Note { try await send("get_note", ["id": .string(id)], as: Note.self) }

    func loadMemories() async {
        guard let api else { return }
        let started = session
        memoryLoads += 1
        let load = memoryLoads // a slow old answer can't undo a change or a newer answer
        do {
            let found = try await api.memories()
            guard started == session, load > memoryShown else { return }
            memoryShown = load; memoriesProblem = nil
            show(found)
        } catch is CancellationError {} catch {
            guard started == session, load > memoryShown else { return }
            memoriesProblem = error.localizedDescription
            if error as? NaviError == .unauthorized { refusals += 1; needsSignIn = true; syncProblem = memoriesProblem }
        }
    }
    private func show(_ found: Memories) {
        let isNews = memories?.waiting != found.waiting
        memories = found
        if isNews { onChange?() }
    }

    // MARK: Changing

    private func changeMemory(_ name: String, _ arguments: [String: JSONValue]) async throws {
        guard let api else { throw NaviError.notConnected }
        let started = session
        let answer = try await api.app(name, arguments)
        guard started == session else { throw CancellationError() }
        memoryShown = memoryLoads // anything still loading may be from before this
        // Shown at once, so a change that was saved never looks undone if the list can't be loaded now.
        if var now = memories { now.apply(name, arguments, answer: try? JSONDecoder().decode(Memory.self, from: answer)); show(now) }
        await loadMemories()
    }
    private func changeMemory(_ name: String, _ memory: Memory, _ more: [String: JSONValue] = [:]) async throws {
        try await changeMemory(name, more.merging(["id": .string(memory.id), "expectedVersion": .int(memory.version)]) { $1 })
    }
    /// Keeps a suggestion, or says that a kept one is still true.
    func keep(_ memory: Memory) async throws { try await changeMemory("keepMemory", memory) }
    /// Also turns down a suggestion. Either way it can be restored.
    func forget(_ memory: Memory) async throws { try await changeMemory("forgetMemory", memory, ["forgotten": .bool(true)]) }
    func restore(_ memory: Memory) async throws { try await changeMemory("forgetMemory", memory, ["forgotten": .bool(false)]) }
    func delete(_ memory: Memory) async throws { try await changeMemory("deleteMemory", ["id": .string(memory.id)]) }
    func addMemory(_ text: String, mayChange: Bool) async throws { try await changeMemory("addMemory", ["text": .string(text), "mayChange": .bool(mayChange)]) }
    /// Saving a suggestion keeps it too.
    func save(_ memory: Memory, text: String, mayChange: Bool) async throws { try await changeMemory("updateMemory", memory, ["text": .string(text), "mayChange": .bool(mayChange), "keep": .bool(true)]) }

    private func send<T: Decodable>(_ tool: String, _ arguments: [String: JSONValue], as type: T.Type) async throws -> T {
        guard let api else { throw NaviError.notConnected }
        let started = session
        let answer = try await api.call(tool, arguments, as: type)
        guard started == session else { throw CancellationError() }
        return answer
    }

    /// Runs a change and reports a failure instead of hiding it. True if it was saved.
    /// A form passes `report` to show the message itself.
    @discardableResult
    func attempt(report: ((String) -> Void)? = nil, _ change: () async throws -> Void) async -> Bool {
        let report = report ?? { self.failure = $0 }
        do { try await change(); return true }
        catch is CancellationError { return false }
        catch NaviError.unreachable { report("Can't reach Navi, so this may not have been saved. Check your internet connection, then try again."); return false }
        catch { report(error.localizedDescription); await refresh(); return false }
    }

    private func apply(_ changed: [NaviTask]) async {
        writes += 1
        for task in changed {
            tasks.removeAll { $0.id == task.id }
            if !task.isDone { tasks.append(task) }
        }
        await saved(at: lastSync ?? Date())
    }
    @discardableResult
    private func update(_ id: String, version: Int, _ changes: [String: JSONValue]) async throws -> NaviTask {
        let item = changes.merging(["id": .string(id), "expectedVersion": .int(version)]) { $1 }
        let changed = try await send("update_tasks", ["updates": .array([.object(item)])], as: [NaviTask].self)
        await apply(changed)
        guard let task = changed.first else { throw NaviError.unexpected("update_tasks result") }
        return task
    }

    /// `requestId` stays the same across retries of one form, so trying again never creates a duplicate. If an earlier try did
    /// get through, Navi answers with that task, and anything typed since is then saved to it.
    @discardableResult
    func create(_ draft: TaskDraft, requestId: String, isRetry: Bool) async throws -> String? {
        let made = try await send("create_tasks", ["tasks": .array([.object(draft.creation)]), "requestId": .string(requestId)], as: [NaviTask].self)
        await apply(made)
        if isRetry, let task = made.first { try await save(draft, to: task) }
        return made.first?.id
    }
    func save(_ draft: TaskDraft, to task: NaviTask) async throws {
        let changes = draft.changes(from: task)
        if !changes.isEmpty { try await update(task.id, version: task.version, changes) }
    }
    func complete(_ task: NaviTask) async throws {
        let after = try await update(task.id, version: task.version, ["status": .string("done")])
        Notifications.shared.clearFailure(task: task.id)
        offerUndo(Undo(task: task, version: after.version))
    }
    private func offerUndo(_ offer: Undo) {
        undo = offer
        Task {
            try? await Task.sleep(for: .seconds(6))
            if undo == offer { undo = nil }
        }
    }
    func undoComplete(_ offer: Undo) async throws {
        undo = nil
        do { try await update(offer.task.id, version: offer.version, ["status": .string(offer.task.status), "dueDate": .optional(offer.task.dueDate), "remindAt": .optional(offer.task.remindAt)]) }
        catch NaviError.unreachable { offerUndo(offer); throw NaviError.unreachable }
    }
    func reschedule(_ task: NaviTask, to day: String) async throws { try await update(task.id, version: task.version, ["dueDate": .string(day)]) }
    func trash(_ task: NaviTask) async throws {
        _ = try await send("trash_item", ["type": .string("task"), "id": .string(task.id)], as: JSONValue.self)
        writes += 1
        tasks.removeAll { $0.id == task.id }
        await saved(at: lastSync ?? Date())
    }

    /// A reminder may be old. If the task moved since, say so rather than complete the wrong occurrence.
    func completeFromReminder(taskId: String, keys: [String]) async throws {
        try await reload()
        guard let task = tasks.first(where: { $0.id == taskId }) else { return } // already finished or deleted
        guard let remindAt = task.remindAt, keys.contains(ReminderPlan.key(taskId, remindAt)) else {
            throw NaviError.rejected("The task was changed or already done after this reminder. Open it to check.")
        }
        try await complete(task)
    }

    // MARK: Apple Watch

    var watchSnapshot: WatchSnapshot { WatchSnapshot(tasks: tasks, isConnected: isConnected, lastSync: lastSync, memories: memories?.waiting, memoriesProblem: memoriesProblem) }

    /// Does what the watch asked, then answers with the newest list, so the watch always ends up showing what is really there.
    func answer(_ request: WatchRequest) async -> WatchReply {
        do {
            guard let api else { throw NaviError.notConnected }
            if request == .refresh {
                async let memories: Void = loadMemories()
                try await reload()
                await memories
                return WatchReply(snapshot: watchSnapshot)
            }
            let started = session
            if let change = request.memoryChange {
                try await changeMemory(change.name, change.arguments)
                return WatchReply(snapshot: watchSnapshot)
            }
            let changed = try await api.perform(request)
            guard started == session else { throw NaviError.notConnected }
            await apply(changed)
            if case .complete(let id, _) = request { Notifications.shared.clearFailure(task: id) }
            return WatchReply(snapshot: watchSnapshot, version: changed.first?.version)
        } catch NaviError.unreachable where request != .refresh {
            return WatchReply(snapshot: watchSnapshot, problem: "Your iPhone can't reach Navi, so this may not have been saved. Check its internet connection, then try again.", isUnsure: true)
        } catch {
            if request != .refresh { await refresh() }
            return WatchReply(snapshot: watchSnapshot, problem: error is CancellationError ? NaviError.notConnected.localizedDescription : error.localizedDescription)
        }
    }

    @discardableResult
    func createNote(title: String, body: String, requestId: String, isRetry: Bool) async throws -> String {
        let made = try await send("create_note", ["title": .string(title), "body": .string(body), "requestId": .string(requestId)], as: Saved.self)
        if isRetry { _ = try await saveNote(try await note(made.id), title: title, body: body) } else { await loadNotes() }
        return made.id
    }
    func saveNote(_ note: Note, title: String, body: String) async throws -> Note {
        var changes: [String: JSONValue] = [:]
        if title != note.title { changes["title"] = .string(title) }
        if body != note.body { changes["body"] = .string(body) }
        if changes.isEmpty { return note }
        changes["id"] = .string(note.id)
        changes["expectedVersion"] = .int(note.version)
        let saved = try await send("update_note", changes, as: Saved.self)
        await loadNotes()
        return Note(id: note.id, title: saved.title, folder: note.folder, body: body, version: saved.version)
    }

    var projects: [(name: String, count: Int)] {
        Dictionary(grouping: tasks.compactMap(\.project)) { $0 }.map { ($0.key, $0.value.count) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// The last synced tasks, so the app opens with something to read when the Mac is unreachable.
private struct Cache: Codable {
    var tasks: [NaviTask]
    var at: Date
    private static var file: URL { .applicationSupportDirectory.appending(path: "tasks.json") }

    static func load() -> Cache? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } }
    func save() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var file = Self.file, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }
    static func clear() { try? FileManager.default.removeItem(at: file) }
}
