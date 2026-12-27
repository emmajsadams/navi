import Foundation
import Observation
import WidgetKit

@MainActor @Observable
final class WatchStore {
    static let shared = WatchStore()

    /// Nil until the phone has sent something.
    private(set) var snapshot: WatchSnapshot?
    /// Set when showing saved tasks because the last refresh failed.
    private(set) var problem: String?
    private(set) var isRefreshing = false
    private(set) var today = Day.string(Date())
    /// A change that did not go through. Shown as an alert.
    var failure: String?

    /// The task as it was before completing it, and the version completing gave it.
    struct Undo: Equatable { var task: NaviTask; var version: Int }
    private(set) var undo: Undo?

    /// A new task that is not confirmed saved. Its text is kept, so it can be sent again.
    struct NewTask: Equatable, Identifiable {
        var title: String, dueDate: String
        /// Stays the same across retries, so none of them makes a duplicate.
        var id = UUID().uuidString
        /// Nil while it is being sent.
        var problem: String?
        /// It may have been saved even though there was a problem.
        var isUnsure = false
    }
    private(set) var unsent: [NewTask] = []

    let isDemo: Bool
    private let phone: Phone
    private let saves: Bool

    init(phone: Phone) { self.phone = phone; isDemo = true; saves = false }
    private init() {
        isDemo = CommandLine.arguments.contains("-demo")
        phone = isDemo ? DemoPhone() : PairedPhone.shared
        saves = true
        if !isDemo, let saved = SavedTasks.load(), !saved.isDemo { snapshot = saved.snapshot }
    }

    var due: DueTasks { DueTasks(snapshot, on: today) }
    var memories: [WatchMemory] { snapshot?.memories ?? [] }
    var memoriesWaiting: Int { snapshot?.memoriesWaiting ?? 0 }

    // MARK: Reading

    func dayMayHaveChanged() { today = Day.string(Date()) }

    /// Messages can arrive out of order. An older one is ignored.
    func receive(_ new: WatchSnapshot) {
        if let snapshot, new.sentAt < snapshot.sentAt { return }
        let old = snapshot
        var new = new
        // Only an answer has the memories themselves. Keep the ones on screen while their number is the same or not known.
        if new.memories == nil, new.isConnected, let old, new.memoriesWaiting == nil || new.memoriesWaiting == old.memoriesWaiting {
            new.memories = old.memories; new.memoriesWaiting = old.memoriesWaiting
        }
        snapshot = new
        dayMayHaveChanged()
        if !new.isConnected { undo = nil; unsent = [] }
        if let synced = new.lastSync, synced > old?.lastSync ?? .distantPast { problem = nil }
        guard saves else { return }
        SavedTasks(snapshot: new.withoutMemories, isDemo: isDemo).save()
        if old?.tasks != new.tasks || old?.leftOut != new.leftOut || old?.isConnected != new.isConnected { WidgetCenter.shared.reloadAllTimelines() }
        Reminders.shared.sync(new)
    }

    func opened() async {
        // Only an open app may ask to send reminders, and the refresh below may not reach the phone.
        if saves, let snapshot { Reminders.shared.sync(snapshot) }
        await refresh()
    }

    func refresh() async {
        dayMayHaveChanged()
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do { try await ask(.refresh); problem = nil } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    @discardableResult
    private func ask(_ request: WatchRequest) async throws -> Int? {
        let reply = try await phone.ask(request)
        receive(reply.snapshot)
        if let problem = reply.problem { throw PhoneProblem(message: problem, isUnsure: reply.isUnsure) }
        return reply.version
    }

    // MARK: Changing

    func complete(_ task: NaviTask) async throws {
        let version = try await ask(.complete(id: task.id, version: task.version))
        if saves { Reminders.shared.clearFailure(task: task.id) }
        if let version { offerUndo(Undo(task: task, version: version)) }
    }
    private func offerUndo(_ offer: Undo) {
        undo = offer
        Task {
            try? await Task.sleep(for: .seconds(10))
            if undo == offer { undo = nil }
        }
    }
    func undoComplete(_ offer: Undo) async throws {
        undo = nil
        do { try await ask(.undo(offer.task, version: offer.version)) }
        catch let problem as PhoneProblem where problem.isUnsure || problem == .away { offerUndo(offer); throw problem }
    }

    func keep(_ memory: WatchMemory) async throws { try await ask(.keepMemory(id: memory.id, version: memory.version)); answered(memory) }
    func discard(_ memory: WatchMemory) async throws { try await ask(.discardMemory(id: memory.id, version: memory.version)); answered(memory) }
    /// The phone may not have been able to load the list again, and then the old one is still here.
    private func answered(_ memory: WatchMemory) {
        guard var now = snapshot, let at = now.memories?.firstIndex(where: { $0.id == memory.id }) else { return }
        now.memories?.remove(at: at)
        now.memoriesWaiting = max(0, (now.memoriesWaiting ?? 1) - 1)
        snapshot = now
    }

    /// Runs a change and reports a failure instead of hiding it.
    func attempt(_ change: () async throws -> Void) async {
        do { try await change() } catch is CancellationError {} catch { failure = error.localizedDescription }
    }

    func add(_ text: String) async {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        dayMayHaveChanged()
        let new = NewTask(title: title, dueDate: today)
        unsent.append(new)
        await send(new)
    }
    func retry(_ new: NewTask) async {
        guard let index = unsent.firstIndex(of: new), new.problem != nil else { return }
        unsent[index].problem = nil
        await send(new)
    }
    func discard(_ new: NewTask) { unsent.removeAll { $0.id == new.id } }

    private func send(_ new: NewTask) async {
        do {
            try await ask(.create(title: new.title, dueDate: new.dueDate, requestId: new.id))
            discard(new)
        } catch {
            guard let index = unsent.firstIndex(where: { $0.id == new.id }) else { return } // the phone was disconnected meanwhile
            unsent[index].problem = error.localizedDescription
            unsent[index].isUnsure = (error as? PhoneProblem)?.isUnsure ?? false
            failure = "\(new.title)\n\n\(error.localizedDescription)"
        }
    }

    /// A reminder may be old. If the task moved since, say so rather than complete the wrong occurrence.
    func completeFromReminder(taskId: String, keys: [String]) async throws {
        try await ask(.refresh)
        guard let task = snapshot?.tasks.first(where: { $0.id == taskId }) else { // already finished or deleted
            if saves { Reminders.shared.clearFailure(task: taskId) }
            return
        }
        guard let remindAt = task.remindAt, keys.contains(ReminderPlan.key(taskId, remindAt)) else {
            throw PhoneProblem(message: "The task was changed or already done after this reminder. Open Navi to check.")
        }
        try await complete(task)
    }
}
