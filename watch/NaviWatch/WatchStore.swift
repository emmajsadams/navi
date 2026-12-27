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
    struct NewTask: Equatable { var title: String; var dueDate: String; var requestId = UUID().uuidString }
    private(set) var unsent: NewTask?
    var addProblem: String?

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

    // MARK: Reading

    func dayMayHaveChanged() { today = Day.string(Date()) }

    /// Messages can arrive out of order. An older one is ignored.
    func receive(_ new: WatchSnapshot) {
        if let snapshot, new.sentAt < snapshot.sentAt { return }
        let old = snapshot
        snapshot = new
        dayMayHaveChanged()
        if !new.isConnected { undo = nil; unsent = nil; addProblem = nil }
        guard saves else { return }
        SavedTasks(snapshot: new, isDemo: isDemo).save()
        if old?.tasks != new.tasks || old?.leftOut != new.leftOut || old?.isConnected != new.isConnected { WidgetCenter.shared.reloadAllTimelines() }
        Reminders.shared.sync(new)
    }

    func refresh() async {
        dayMayHaveChanged()
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do { try await ask(.refresh); problem = nil } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    @discardableResult
    private func ask(_ request: WatchRequest) async throws -> NaviTask? {
        let reply = try await phone.ask(request)
        receive(reply.snapshot)
        if let problem = reply.problem { throw PhoneProblem(message: problem, isUnsure: reply.isUnsure) }
        return reply.task
    }

    // MARK: Changing

    func complete(_ task: NaviTask) async throws {
        guard let after = try await ask(.complete(id: task.id, version: task.version)) else { return }
        offerUndo(Undo(task: task, version: after.version))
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

    /// Runs a change and reports a failure instead of hiding it.
    func attempt(_ change: () async throws -> Void) async {
        do { try await change() } catch is CancellationError {} catch { failure = error.localizedDescription }
    }

    func add(_ text: String) async {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        dayMayHaveChanged()
        unsent = NewTask(title: title, dueDate: today)
        await sendUnsent()
    }
    func sendUnsent() async {
        guard let new = unsent else { return }
        do {
            try await ask(.create(title: new.title, dueDate: new.dueDate, requestId: new.requestId))
            if unsent == new { unsent = nil }
        } catch { if unsent == new { addProblem = error.localizedDescription } }
    }
    func discardUnsent() { unsent = nil }

    /// A reminder may be old. If the task moved since, say so rather than complete the wrong occurrence.
    func completeFromReminder(taskId: String, keys: [String]) async throws {
        try await ask(.refresh)
        guard let task = snapshot?.tasks.first(where: { $0.id == taskId }) else { return } // already finished or deleted
        guard let remindAt = task.remindAt, keys.contains(ReminderPlan.key(taskId, remindAt)) else {
            throw PhoneProblem(message: "The task was changed or already done after this reminder. Open Navi to check.")
        }
        try await complete(task)
    }
}
