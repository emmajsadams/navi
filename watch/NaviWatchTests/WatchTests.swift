import SwiftUI
import WidgetKit
import XCTest
@testable import NaviWatch

final class WatchTests: XCTestCase {
    private let now = Day.date("2026-03-10T12:00")!
    private func task(_ id: String, _ due: String?, remindAt: String? = nil, title: String = "Task") -> NaviTask {
        NaviTask(id: id, title: title, description: String(repeating: "long ", count: 50), dueDate: due, remindAt: remindAt, labels: ["a"])
    }
    private func snapshot(_ tasks: [NaviTask], limit: Int = WatchSnapshot.limit) -> WatchSnapshot { WatchSnapshot(tasks: tasks, isConnected: true, lastSync: now, now: now, limit: limit) }

    // MARK: Messages

    func testThePhoneSendsOnlyWhatTheWatchNeeds() {
        var done = task("done", "2026-03-10")
        done.status = "done"
        let sent = snapshot([task("someday", nil), task("later", "2026-04-20"), task("soon", "2026-03-12"), task("remind", nil, remindAt: "2026-05-01T09:00"), task("late", "2026-01-01"), task("today", "2026-03-10"), done])
        XCTAssertEqual(sent.tasks.map(\.id), ["late", "today", "remind", "soon"])
        XCTAssertTrue(sent.tasks.allSatisfy { $0.description.isEmpty && $0.labels.isEmpty })
        XCTAssertEqual(sent.leftOut, 0)
    }

    func testAHugeListStillFitsAndSaysWhatIsMissing() throws {
        let many = (1...600).map { task("\($0)", "2026-03-10", title: String(repeating: "é", count: 400)) }
        let sent = snapshot(many)
        XCTAssertGreaterThan(sent.tasks.count, 20)
        XCTAssertEqual(sent.tasks.count + sent.leftOut, 600)
        XCTAssertLessThan(try JSONEncoder().encode(sent).count, 60_000)
        XCTAssertEqual(DueTasks(sent, on: "2026-03-10").count, 600)
    }

    func testMessagesSurviveTheTrip() throws {
        for request in [WatchRequest.refresh, .complete(id: "a", version: 3), .undo(task("a", "2026-03-10"), version: 4), .create(title: "Hi", dueDate: "2026-03-10", requestId: "r"), .keepMemory(id: "m", version: 1), .discardMemory(id: "m", version: 2)] {
            XCTAssertEqual(WatchMessage.decode(WatchRequest.self, from: try WatchMessage.encode(request)), request)
        }
        XCTAssertNil(WatchMessage.decode(WatchRequest.self, from: ["other": "thing"]))
    }

    // MARK: What is due

    func testTomorrowIsRightWithoutHearingFromThePhone() {
        let entries = DueProvider.entries(snapshot([task("a", "2026-03-10"), task("b", "2026-03-11"), task("c", "2026-03-20", remindAt: "2026-03-20T09:00")]), now: now)
        XCTAssertEqual(entries.count, 8)
        XCTAssertEqual(entries[0].due?.summary, "1 today")
        XCTAssertEqual(entries[1].date, Day.date("2026-03-11"))
        XCTAssertEqual(entries[1].due?.summary, "1 today, 1 overdue")
        XCTAssertEqual(entries[2].due?.summary, "2 overdue")
        XCTAssertEqual(DueProvider.entries(snapshot([]), now: now)[0].due?.summary, "Nothing due")
    }

    func testTheComplicationShowsNothingWhenDisconnected() {
        XCTAssertNil(DueProvider.entries(nil, now: now)[0].due)
        XCTAssertNil(DueProvider.entries(WatchSnapshot(tasks: [], isConnected: false, lastSync: nil), now: now)[0].due)
    }

    func testTheSavedListReadsBack() {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let saved = SavedTasks(snapshot: snapshot([task("a", "2026-03-10")]))
        saved.save(to: file)
        XCTAssertEqual(SavedTasks.load(from: file), saved)
        XCTAssertNotNil(SavedTasks.file, "the complication can only read the list if the app group is set up")
    }

    // MARK: Changes

    @MainActor func testKeepingAndDiscardingMemories() async throws {
        let store = WatchStore(phone: DemoPhone())
        await store.refresh()
        XCTAssertEqual(store.memoriesWaiting, 2)
        let first = store.memories[0], second = store.memories[1]
        XCTAssertEqual(first.replaces, "Works at a bookshop")
        try await store.keep(first)
        XCTAssertEqual(store.memories, [second])
        try await store.discard(second)
        XCTAssertEqual(store.memoriesWaiting, 0)
        do { try await store.keep(second); XCTFail("should fail") } catch {}
    }
    @MainActor func testMemoriesComeOnlyInAnswers() async throws {
        let store = WatchStore(phone: DemoPhone())
        await store.refresh()
        let shown = store.memories
        XCTAssertEqual(shown.count, 2)
        func pushed(_ waiting: Int?, connected: Bool = true) -> WatchSnapshot {
            var new = store.snapshot!.withoutMemories
            new.memoriesWaiting = waiting; new.isConnected = connected; new.sentAt = Date()
            return new
        }
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(pushed(2)), as: UTF8.self).contains(shown[0].text), "the system stores what is pushed")
        store.receive(pushed(2)); XCTAssertEqual(store.memories, shown)
        store.receive(pushed(nil)); XCTAssertEqual(store.memories, shown, "the phone not knowing doesn't mean there are none")
        store.receive(pushed(3)); XCTAssertEqual(store.memories, []); XCTAssertEqual(store.memoriesWaiting, 3)
        await store.refresh(); XCTAssertEqual(store.memories, shown)
        store.receive(pushed(nil, connected: false)); XCTAssertEqual(store.memories, []); XCTAssertEqual(store.memoriesWaiting, 0)
    }
    @MainActor func testASavedAnswerShowsEvenIfThePhoneCannotLoadTheList() async throws {
        let store = WatchStore(phone: ForgetfulPhone())
        await store.refresh()
        let first = store.memories[0], second = store.memories[1]
        try await store.keep(first)
        XCTAssertEqual(store.memories, [second])
        XCTAssertEqual(store.memoriesWaiting, 1)
        try await store.discard(second)
        XCTAssertEqual(store.memoriesWaiting, 0)
    }
    func testAPhoneAppWithoutMemoryStillWorks() throws {
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot([task("a", "2026-03-10")]))) as! [String: Any]
        old["memories"] = nil; old["memoriesWaiting"] = nil
        let read = try JSONDecoder().decode(WatchSnapshot.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(read.memories)
        XCTAssertEqual(read.tasks.map(\.id), ["a"])
    }

    @MainActor func testUndoBringsBackTheDateAndReminder() async throws {
        let store = WatchStore(phone: DemoPhone())
        await store.refresh()
        let ferns = store.due.today.first { $0.id == "1" }!
        try await store.complete(ferns)
        XCTAssertEqual(store.snapshot?.tasks.first { $0.id == "1" }?.dueDate, Day.add(7, to: ferns.dueDate!), "a repeating task moves to its next date")
        XCTAssertFalse(store.due.today.contains { $0.id == "1" })
        try await store.undoComplete(store.undo!)
        let back = store.due.today.first { $0.id == "1" }
        XCTAssertEqual(back?.remindAt, ferns.remindAt)
        XCTAssertNil(store.undo)
    }

    @MainActor func testAnAddWhoseAnswerIsLostIsNotDuplicated() async {
        let store = WatchStore(phone: LostReply())
        await store.refresh()
        await store.add("  Buy stamps ")
        XCTAssertEqual(store.unsent.map(\.title), ["Buy stamps"])
        XCTAssertEqual(store.unsent.first?.problem, PhoneProblem.silent.message)
        XCTAssertEqual(store.unsent.first?.isUnsure, true)
        XCTAssertNotNil(store.failure)
        await store.retry(store.unsent[0])
        XCTAssertEqual(store.unsent, [])
        XCTAssertEqual(store.due.today.filter { $0.title == "Buy stamps" }.count, 1)
    }

    @MainActor func testTwoFailedAddsAreBothKept() async {
        let store = WatchStore(phone: SlowFailure())
        await store.refresh()
        let first = Task { await store.add("First") }
        try? await Task.sleep(for: .milliseconds(50))
        await store.add("Second")
        await first.value
        XCTAssertEqual(store.unsent.map(\.title), ["First", "Second"])
        XCTAssertTrue(store.unsent.allSatisfy { $0.problem == PhoneProblem.away.message })
        store.discard(store.unsent[0])
        XCTAssertEqual(store.unsent.map(\.title), ["Second"])
    }

    @MainActor func testNewsFromThePhoneClearsAnOldProblem() async {
        let store = WatchStore(phone: Unreachable())
        store.receive(WatchSnapshot(tasks: [], isConnected: true, lastSync: now, now: now))
        await store.refresh()
        XCTAssertNotNil(store.problem)
        store.receive(WatchSnapshot(tasks: [], isConnected: true, lastSync: now, now: now.addingTimeInterval(1)))
        XCTAssertNotNil(store.problem, "the phone has heard nothing new")
        store.receive(WatchSnapshot(tasks: [], isConnected: true, lastSync: now.addingTimeInterval(2), now: now.addingTimeInterval(2)))
        XCTAssertNil(store.problem)
    }

    @MainActor func testAFailedCompleteKeepsTheTask() async {
        let store = WatchStore(phone: LostReply())
        await store.refresh()
        let invoice = store.due.today.first { $0.id == "2" }!
        await store.attempt { try await store.complete(invoice) }
        XCTAssertEqual(store.failure, PhoneProblem.away.message)
        XCTAssertTrue(store.due.today.contains(invoice))
        XCTAssertNil(store.undo)
    }

    func testOnlyTheFirstAnswerCounts() async {
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WatchReply, Error>) in
                let done = FirstAnswer(continuation)
                done.finish(.failure(.silent)) // ran out of time
                done.finish(.success(WatchReply(snapshot: snapshot([])))) // resuming twice would crash
            }
            XCTFail("should fail")
        } catch { XCTAssertEqual(error as? PhoneProblem, .silent) }
    }

    @MainActor func testALateMessageDoesNotBringBackAFinishedTask() async {
        let store = WatchStore(phone: DemoPhone())
        let old = WatchSnapshot(tasks: [task("a", "2026-03-10")], isConnected: true, lastSync: now, now: now)
        store.receive(WatchSnapshot(tasks: [], isConnected: true, lastSync: now, now: now.addingTimeInterval(5)))
        store.receive(old)
        XCTAssertEqual(store.snapshot?.tasks, [])
    }

    @MainActor func testDisconnectingThePhoneClearsTheWatch() async throws {
        let store = WatchStore(phone: DemoPhone())
        await store.refresh()
        try await store.complete(store.due.today[0])
        store.receive(WatchSnapshot(tasks: [], isConnected: false, lastSync: nil))
        XCTAssertEqual(store.snapshot?.tasks, [])
        XCTAssertNil(store.undo)
    }

    @MainActor func testAnOldReminderDoesNotCompleteTheNextOccurrence() async throws {
        let store = WatchStore(phone: DemoPhone())
        await store.refresh()
        let key = ReminderPlan.key("1", store.due.today.first { $0.id == "1" }!.remindAt!)
        try await store.completeFromReminder(taskId: "1", keys: [key])
        let next = store.snapshot?.tasks.first { $0.id == "1" }
        do { try await store.completeFromReminder(taskId: "1", keys: [key]); XCTFail("should say it changed") } catch {}
        XCTAssertEqual(store.snapshot?.tasks.first { $0.id == "1" }, next)
    }

    // MARK: Look

    /// Xcode reads a component written as "1" as 1 of 255, which once made every button in the iPhone app invisible.
    @MainActor func testColoursAreOpaque() {
        for name in ["AccentColor", "Background", "Panel", "PrimaryText", "SecondaryText", "Overdue", "Selected"] {
            XCTAssertEqual(UIColor(named: name)?.cgColor.alpha, 1, name)
        }
        XCTAssertEqual(UIColor(named: "AccentColor")?.cgColor.components?[1] ?? 0, 211 / 255, accuracy: 0.01)
    }

    @MainActor func testComplicationsDraw() throws {
        let today = Day.string(Date())
        let tasks = [NaviTask(id: "1", title: "Send the invoice", dueDate: today), NaviTask(id: "2", title: "Return library books", dueDate: Day.add(-3, to: today))]
        let due = DueEntry(date: Date(), due: DueTasks(WatchSnapshot(tasks: tasks, isConnected: true, lastSync: nil)))
        let sizes: [(WidgetFamily, String, CGSize)] = [(.accessoryCircular, "circular", .init(width: 50, height: 50)), (.accessoryRectangular, "rectangular", .init(width: 180, height: 60)), (.accessoryInline, "inline", .init(width: 180, height: 24))]
        for (state, entry) in [("due", due), ("empty", DueEntry(date: Date(), due: DueTasks(WatchSnapshot(tasks: [], isConnected: true, lastSync: nil)))), ("disconnected", DueEntry(date: Date()))] {
            for (family, name, size) in sizes {
                let renderer = ImageRenderer(content: DueView(entry: entry, family: family).frame(width: size.width, height: size.height).background(.black).environment(\.colorScheme, .dark))
                renderer.scale = 3
                let shot = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
                shot.name = "complication-\(name)-\(state)"; shot.lifetime = .keepAlways
                add(shot)
            }
        }
    }
}

/// Saves the first new task but loses the answer. Completing always fails, as if the phone had gone out of range.
private actor LostReply: Phone {
    private let phone = DemoPhone()
    private var made: (id: String, reply: WatchReply)?
    func ask(_ request: WatchRequest) async throws -> WatchReply {
        switch request {
        case .create(_, _, let id):
            if let made, made.id == id { return made.reply }
            made = (id, try await phone.ask(request))
            throw PhoneProblem.silent
        case .complete: throw PhoneProblem.away
        default: return try await phone.ask(request)
        }
    }
}

private struct Unreachable: Phone {
    func ask(_ request: WatchRequest) async throws -> WatchReply { throw PhoneProblem.away }
}

/// Every add fails, but only after a while, as when the phone has a bad connection.
private struct SlowFailure: Phone {
    let phone = DemoPhone()
    func ask(_ request: WatchRequest) async throws -> WatchReply {
        guard case .create = request else { return try await phone.ask(request) }
        try await Task.sleep(for: .milliseconds(200))
        throw PhoneProblem.away
    }
}

/// Makes changes, but then can't load the memories, as when iOS had closed the iPhone app and the connection drops.
private struct ForgetfulPhone: Phone {
    private let demo = DemoPhone()
    func ask(_ request: WatchRequest) async throws -> WatchReply {
        var reply = try await demo.ask(request)
        if request != .refresh { reply.snapshot.memories = nil; reply.snapshot.memoriesWaiting = nil; reply.snapshot.memoriesProblem = "Can't reach Navi." }
        return reply
    }
}
