import AppKit
import SwiftUI
import XCTest
@testable import Navi

@MainActor
final class EditTests: XCTestCase {
    private var api: Elsewhere!
    private var store: Store!
    private var model: AppModel!

    override func setUp() async throws {
        api = Elsewhere()
        store = Store(api: api)
        await store.refresh()
        model = AppModel(store: store)
    }
    private func listed(_ id: String) -> NaviTask? { store.tasks.first { $0.id == id } }

    // MARK: Tasks

    func testATaskEditKeepsAChangeMadeElsewhere() async throws {
        model.select(task: "2")
        let edit = try XCTUnwrap(model.task)
        edit.draft.priority = 3
        try await api.changeTask("2", ["description": .string("Ask about the discount.")])

        let first = await edit.save(to: store)
        XCTAssertNil(first, "nothing is saved until the person has seen the other change")
        XCTAssertNotNil(edit.problem)
        XCTAssertEqual(edit.draft.description, "Ask about the discount.")
        XCTAssertEqual(edit.draft.priority, 3)

        let second = await edit.save(to: store)
        XCTAssertEqual(second, "2")
        XCTAssertEqual(listed("2")?.description, "Ask about the discount.")
        XCTAssertEqual(listed("2")?.priority, 3)
        XCTAssertFalse(edit.isChanged)
    }

    func testAnUntouchedTaskFollowsTheNewestVersion() async throws {
        model.select(task: "2")
        try await api.changeTask("2", ["title": .string("Send both invoices")])
        await store.refresh()
        model.tasksChanged()
        XCTAssertEqual(model.task?.draft.title, "Send both invoices")
        XCTAssertEqual(model.task?.isChanged, false)
    }

    func testARefreshDoesNotReplaceWhatIsBeingTyped() async throws {
        model.select(task: "2")
        model.task?.draft.title = "Send the invoice today"
        try await api.changeTask("2", ["title": .string("Send both invoices")])
        await store.refresh()
        model.tasksChanged()
        XCTAssertEqual(model.task?.draft.title, "Send the invoice today")
    }

    func testSavingATaskFinishedElsewhereSaysSo() async throws {
        model.select(task: "2")
        let edit = try XCTUnwrap(model.task)
        edit.draft.title = "Send the invoice today"
        try await api.changeTask("2", ["status": .string("done")])
        let saved = await edit.save(to: store)
        XCTAssertNil(saved)
        XCTAssertEqual(edit.problem?.contains("finished or deleted"), true)
        model.tasksChanged()
        XCTAssertEqual(model.task?.draft.title, "Send the invoice today", "still there to copy")
        edit.revert()
        model.tasksChanged()
        XCTAssertNil(model.task)
    }

    func testMovingAwayKeepsWhatWasTyped() async throws {
        model.select(task: "2")
        model.task?.draft.title = "Send the invoice today"
        model.select(task: "4")
        XCTAssertEqual(model.unsavedCount, 1)
        model.place = .notes
        model.showUnsaved()
        XCTAssertNotEqual(model.place, .notes)
        XCTAssertEqual(model.task?.draft.title, "Send the invoice today")
        model.task?.revert()
        XCTAssertEqual(model.unsavedCount, 0)
    }

    func testMarkingDoneSavesTheEditFirst() async throws {
        model.select(task: "1") // repeats weekly
        model.task?.draft.title = "Water every fern"
        await model.complete(try XCTUnwrap(listed("1")))
        XCTAssertEqual(listed("1")?.title, "Water every fern")
        XCTAssertEqual(listed("1")?.dueDate, Day.add(7, to: Day.string(Date())))
    }

    func testMarkingDoneStopsIfTheEditCannotBeSaved() async throws {
        model.select(task: "2")
        model.task?.draft.title = "Send the invoice today"
        try await api.changeTask("2", ["description": .string("On hold.")])
        await model.complete(try XCTUnwrap(listed("2")))
        XCTAssertNotNil(listed("2"))
        XCTAssertNotNil(model.task?.problem)
    }

    func testUndoFromTheEditMenu() async throws {
        let manager = UndoManager()
        model.undoManager = manager
        let before = try XCTUnwrap(listed("1"))
        await model.complete(before)
        XCTAssertNotEqual(listed("1")?.dueDate, before.dueDate)
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        for _ in 0..<100 where listed("1")?.dueDate != before.dueDate { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(listed("1")?.dueDate, before.dueDate)
        XCTAssertEqual(listed("1")?.remindAt, before.remindAt)
    }

    func testAFailedAddKeepsTheTextAndRetriesOnce() async throws {
        let edit = TaskEdit(new: TaskDraft())
        edit.draft.title = "Buy stamps"
        await api.loseNextReply()
        let first = await edit.save(to: store)
        XCTAssertNil(first)
        XCTAssertNotNil(edit.problem)
        XCTAssertEqual(edit.draft.title, "Buy stamps")
        let second = await edit.save(to: store)
        XCTAssertNotNil(second)
        XCTAssertNil(edit.problem)
        await store.refresh()
        XCTAssertEqual(store.tasks.filter { $0.title == "Buy stamps" }.count, 1)
    }

    func testBothSidesChangingTheSameFieldShowsTheOther() async throws {
        model.select(task: "2")
        let edit = try XCTUnwrap(model.task)
        edit.draft.description = "Mine"
        edit.draft.priority = 3
        try await api.changeTask("2", ["description": .string("Theirs")])
        let first = await edit.save(to: store)
        XCTAssertNil(first)
        XCTAssertEqual(edit.clash?.fields, ["details"])
        XCTAssertEqual(edit.clash?.message.contains("Theirs"), true, "the person can read what they would replace")
        XCTAssertEqual(edit.draft.description, "Mine")
        XCTAssertEqual(listed("2")?.description, "Theirs", "nothing is replaced yet")

        edit.useTheirs()
        XCTAssertEqual(edit.draft.description, "Theirs")
        XCTAssertEqual(edit.draft.priority, 3, "the edit that didn't clash stays")
        XCTAssertNil(edit.clash)
    }

    /// Leaves task 2 with its details changed here and somewhere else, and another task on screen.
    private func clash() async throws -> TaskEdit {
        model.select(task: "2")
        let edit = try XCTUnwrap(model.task)
        edit.draft.description = "Mine"
        try await api.changeTask("2", ["description": .string("Theirs")])
        await model.save()
        model.select(task: "4")
        XCTAssertNotNil(edit.clash)
        return edit
    }

    func testNothingIsSavedUntilTheClashIsAnswered() async throws {
        let edit = try await clash()
        let task = try XCTUnwrap(listed("2"))
        await model.reschedule(task, to: Day.add(1, to: Day.string(Date())))
        XCTAssertEqual(listed("2")?.description, "Theirs")
        XCTAssertEqual(listed("2")?.dueDate, task.dueDate)
        XCTAssertTrue(model.task === edit, "the task opens, to ask")
        await model.complete(task)
        await model.save()
        XCTAssertEqual(listed("2")?.description, "Theirs")
        XCTAssertNotNil(edit.clash)

        edit.clash = nil // Keep mine
        await model.save()
        XCTAssertEqual(listed("2")?.description, "Mine")
    }

    func testOpeningATaskWithAClashAsks() async throws {
        let edit = try await clash()
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TaskDetail(edit: edit).environment(model).environment(store))
        window.orderBack(nil)
        defer { window.attachedSheet.map(window.endSheet); window.close() }
        for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(window.attachedSheet)
    }

    func testARepeatAddedElsewhereIsNotDroppedSilently() async throws {
        model.select(task: "2")
        let edit = try XCTUnwrap(model.task)
        edit.draft.setDue(nil)
        try await api.changeTask("2", ["recurrence": .object(["every": .int(1), "unit": .string("week")])])
        await model.save()
        XCTAssertEqual(edit.clash?.fields, ["due date", "repeats"])
        edit.useTheirs()
        XCTAssertEqual(edit.draft.recurrence?.label, "Weekly")
        XCTAssertNotNil(edit.draft.dueDate, "a repeat needs a due date")

        model.select(task: "1") // repeats already
        let other = try XCTUnwrap(model.task)
        other.draft.setDue(nil)
        try await api.changeTask("1", ["recurrence": .object(["every": .int(1), "unit": .string("month")])])
        await model.save()
        XCTAssertEqual(other.clash?.fields.sorted(), ["due date", "repeats"])
    }

    func testTheOtherVersionKeepsItsRepeat() async throws {
        model.select(task: "1") // repeats weekly
        let edit = try XCTUnwrap(model.task)
        edit.draft.setDue(nil)
        try await api.changeTask("1", ["status": .string("done")])
        await model.save()
        XCTAssertEqual(edit.clash?.fields, ["due date", "repeats"])
        edit.useTheirs()
        XCTAssertEqual(edit.draft.recurrence?.label, "Weekly")
        XCTAssertFalse(edit.isChanged)
    }

    /// A repeat needs a due date, so the two can't be joined separately. Tries every mix of both.
    func testNoMixOfDueDatesAndRepeatsLosesAChange() {
        let week = Recurrence(every: 1, unit: "week"), month = Recurrence(every: 1, unit: "month")
        let states: [(due: String?, repeats: Recurrence?)] = [(nil, nil)] + ["2026-12-01", "2026-12-02", "2026-12-03"].flatMap { day in [nil, week, month].map { (day, $0) } }
        for before in states { for typed in states { for new in states {
            func task(_ s: (due: String?, repeats: Recurrence?)) -> NaviTask { NaviTask(id: "1", title: "Water the ferns", dueDate: s.due, recurrence: s.repeats) }
            let (mine, clash) = Clash.merge(typed: TaskDraft(task(typed)), from: task(before), onto: task(new))
            let about = "\(before) typed \(typed) other \(new)"
            // Every change made here is in `mine`. Every change made elsewhere is in the other version, or in `mine` if nothing is asked.
            let theirs = clash?.theirs ?? mine
            if typed.due != before.due { XCTAssertEqual(mine.dueDate, typed.due, about) }
            if typed.repeats != before.repeats { XCTAssertEqual(mine.recurrence, typed.repeats, about) }
            if new.due != before.due { XCTAssertEqual(theirs.dueDate, new.due, about) }
            if new.repeats != before.repeats { XCTAssertEqual(theirs.recurrence, new.repeats, about) }
            // Removing the date also clears the repeat, so taking the other version must bring both back, and the other way round.
            if clash != nil, before.due != nil, typed.due == nil { XCTAssertEqual(theirs.recurrence, new.repeats, about) }
            if clash != nil, before.due != nil, new.due == nil { XCTAssertEqual(mine.recurrence, typed.repeats, about) }
            for draft in [mine, theirs] where draft.dueDate == nil { XCTAssertNil(draft.recurrence, about) }
            if let clash { XCTAssertEqual(Set(clash.fields).count, clash.fields.count, about) }
        } } }
    }

    func testAnOldNoteSearchThatFailsSaysNothing() async throws {
        await store.loadNotes(matching: "lighthouse")
        await api.slow(search: "lighthouse", fails: true)
        let old = Task { await store.loadNotes() }
        try await Task.sleep(for: .milliseconds(30))
        await store.loadNotes(matching: "sage")
        await api.slow(search: nil, fails: true)
        await old.value
        XCTAssertNil(store.notesProblem)
    }

    func testAnOldNoteSearchDoesNotReplaceANewerOne() async throws {
        await store.loadNotes(matching: "lighthouse")
        await api.slow(search: "lighthouse")
        let old = Task { await store.loadNotes() }
        try await Task.sleep(for: .milliseconds(30))
        await store.loadNotes(matching: "sage")
        XCTAssertEqual(store.notes.map(\.id), ["n2"])
        await api.slow(search: nil)
        await old.value
        XCTAssertEqual(store.notes.map(\.id), ["n2"])
    }

    func testMarkingDoneWaitsForASaveThatIsRunning() async throws {
        model.select(task: "2")
        let edit = try XCTUnwrap(model.task)
        edit.draft.title = "Send the invoice today"
        await api.hold()
        let saving = Task { await edit.save(to: store) }
        while !edit.saving { await Task.yield() }
        let task = try XCTUnwrap(listed("2"))
        let done = Task { await model.complete(task) }
        try await Task.sleep(for: .milliseconds(50))
        await api.release()
        _ = await saving.value; await done.value
        XCTAssertNil(listed("2"))
    }

    // MARK: Adding

    func testQuickAddKeepsWhatIsTypedDuringASave() async throws {
        model.quickAdd.draft.title = "Buy milk"
        await api.hold()
        let saving = Task { await model.saveQuickAdd() }
        while !model.quickAdd.saving { await Task.yield() }
        model.quickAdd.draft.title = "Call plumber"
        await api.release()
        let added = await saving.value
        XCTAssertEqual(added, "Buy milk")
        XCTAssertEqual(model.quickAdd.draft.title, "Call plumber")
        let next = await model.saveQuickAdd()
        XCTAssertEqual(next, "Call plumber")
        XCTAssertEqual(store.tasks.filter { ["Buy milk", "Call plumber"].contains($0.title) }.count, 2)
    }

    func testQuickAddNeverRenamesAnEarlierTask() async throws {
        model.quickAdd.draft.title = "Buy milk"
        await api.loseNextReply()
        let lost = await model.saveQuickAdd()
        XCTAssertNil(lost)
        model.quickAdd.draft.title = "Call plumber"
        let added = await model.saveQuickAdd()
        XCTAssertEqual(added, "Call plumber")
        await store.refresh()
        XCTAssertEqual(store.tasks.filter { ["Buy milk", "Call plumber"].contains($0.title) }.count, 2)
    }

    func testQuickAddTriedAgainAddsOnce() async throws {
        model.quickAdd.draft.title = "Buy milk"
        await api.loseNextReply()
        _ = await model.saveQuickAdd()
        _ = await model.saveQuickAdd()
        await store.refresh()
        XCTAssertEqual(store.tasks.filter { $0.title == "Buy milk" }.count, 1)
    }

    func testAnEarlierSaveLeavesANewerSheetOpen() async throws {
        model.startTask()
        model.newTask?.draft.title = "First"
        await api.hold()
        let saving = Task { await model.saveNewTask() }
        while model.newTask?.saving != true { await Task.yield() }
        model.newTask = nil
        model.startTask()
        model.newTask?.draft.title = "Second"
        await api.release()
        await saving.value
        XCTAssertEqual(model.newTask?.draft.title, "Second")
    }

    func testAnEarlierSaveLeavesANewerNoteOpen() async throws {
        model.startNote()
        model.newNote?.title = "First"
        await api.hold()
        let saving = Task { await model.saveNewNote() }
        while model.newNote?.saving != true { await Task.yield() }
        model.newNote = nil
        model.startNote()
        model.newNote?.title = "Second"
        await api.release()
        await saving.value
        XCTAssertEqual(model.newNote?.title, "Second")
    }

    // MARK: The window

    func testGoingBackToUnsavedTextOpensTheWindow() {
        model.select(task: "2")
        model.task?.draft.title = "Send the invoice today"
        let before = model.windowRequests
        model.showUnsaved()
        XCTAssertGreaterThan(model.windowRequests, before)
    }

    func testTheWindowCanBeClosedFromTheKeyboard() throws {
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        let items = all(try XCTUnwrap(NSApp.mainMenu))
        XCTAssertTrue(items.contains { $0.keyEquivalent == "w" && $0.keyEquivalentModifierMask == .command }, "\(items.map(\.title))")
    }

    // MARK: Notes

    func testSavingANoteKeepsTheSearch() async throws {
        await store.loadNotes(matching: "lighthouse")
        XCTAssertEqual(store.notes.map(\.id), ["n1"])
        let edit = NoteEdit(id: "n1")
        await edit.load(from: store)
        edit.text += " More."
        _ = await edit.save(to: store)
        XCTAssertEqual(store.notes.map(\.id), ["n1"])
    }

    func testANoteChangedElsewhereAsksFirst() async throws {
        let edit = NoteEdit(id: "n2")
        await edit.load(from: store)
        edit.isEditing = true
        edit.text = "Mine"
        try await api.changeNote("n2", body: "Theirs")

        let saved = await edit.save(to: store)
        XCTAssertNil(saved)
        XCTAssertEqual(edit.theirs?.body, "Theirs")
        XCTAssertEqual(edit.text, "Mine")
        let kept = try await store.note("n2").body
        XCTAssertEqual(kept, "Theirs", "nothing is replaced without a yes")

        await edit.replaceTheirs(in: store)
        let replaced = try await store.note("n2").body
        XCTAssertEqual(replaced, "Mine")
        XCTAssertFalse(edit.isEditing)
    }

    func testUsingTheOtherVersionOfANote() async throws {
        let edit = NoteEdit(id: "n2")
        await edit.load(from: store)
        edit.text = "Mine"
        try await api.changeNote("n2", body: "Theirs")
        _ = await edit.save(to: store)
        edit.useTheirs()
        XCTAssertEqual(edit.text, "Theirs")
        XCTAssertFalse(edit.isChanged)
    }

    func testReloadingANoteDoesNotReplaceWhatIsBeingTyped() async throws {
        let edit = NoteEdit(id: "n2")
        await edit.load(from: store)
        edit.isEditing = true
        edit.text = "Mine"
        await edit.load(from: store)
        XCTAssertEqual(edit.text, "Mine")
    }

    // MARK: Signing in

    private struct Ended: NaviAPI {
        func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data { throw NaviError.unauthorized }
    }
    func testAnEndedSessionAsksToSignInAgainAndKeepsWhatIsTyped() async {
        let store = Store(api: Ended()), model = AppModel(store: store)
        model.startTask()
        model.newTask?.draft.title = "Half typed"
        await store.refresh()
        XCTAssertTrue(store.needsSignIn)
        XCTAssertEqual(store.syncProblem, "You're signed out of Navi. Sign in again.")
        XCTAssertEqual(model.newTask?.draft.title, "Half typed")
        XCTAssertEqual(NaviError.notConnected.localizedDescription, "Sign in to Navi first.")
        XCTAssertFalse(NaviError.unreachable.localizedDescription.contains("Tailscale"))
    }
    /// The tasks and the memories are asked for together, and the session can end in between.
    private actor EndsBetween: NaviAPI {
        private var refused = false
        func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
            for _ in 0..<10_000 where !refused { await Task.yield() }
            for _ in 0..<200 { await Task.yield() } // the refusal is shown first
            return try JSONEncoder().encode(TaskPage(tasks: [], truncated: false))
        }
        func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data { refused = true; throw NaviError.unauthorized }
    }
    func testAnOlderAnswerDoesNotHideThatTheSessionEnded() async {
        let store = Store(api: EndsBetween())
        await store.refresh()
        XCTAssertNotNil(store.lastSync, "the tasks did arrive")
        XCTAssertTrue(store.needsSignIn)
        XCTAssertEqual(store.syncProblem, NaviError.unauthorized.localizedDescription)
    }
    /// Two windows have the button. A second session would stay open with nobody using it.
    func testOnlyOneSignInAtATime() async throws {
        let first = Task { try await store.signIn { $0 } }
        for _ in 0..<100 where !store.isSigningIn { await Task.yield() }
        XCTAssertTrue(store.isSigningIn)
        do { try await store.signIn { $0 }; XCTFail("should not start") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await store.signOut()
        XCTAssertTrue(store.isConnected, "signing out waits too")
        try await first.value
        XCTAssertFalse(store.isSigningIn)
        XCTAssertTrue(store.isConnected)
    }
    /// Settings can still ask while the main window signs in.
    func testASignOutThatHasToWaitKeepsWhatWasTyped() async throws {
        model.startTask()
        model.newTask?.draft.title = "Half typed"
        let signIn = Task { try await store.signIn { $0 } }
        for _ in 0..<100 where !store.isSigningIn { await Task.yield() }
        XCTAssertTrue(store.isSigningIn)
        await model.signOut()
        XCTAssertTrue(store.isConnected)
        XCTAssertEqual(model.newTask?.draft.title, "Half typed")
        XCTAssertNotNil(store.failure, "says why nothing happened")
        try await signIn.value
    }
    private actor NoNoteAtFirst: NaviAPI {
        private let demo = DemoAPI()
        private var ended = true
        func resume() { ended = false }
        func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
            if tool == "get_note", ended { throw NaviError.unauthorized }
            return try await demo.call(tool, arguments)
        }
    }
    func testANoteThatCouldNotOpenOpensAfterSigningInAgain() async throws {
        let api = NoNoteAtFirst(), store = Store(api: api), model = AppModel(store: store)
        await store.loadNotes()
        model.select(note: "n2")
        await model.note?.load(from: store)
        XCTAssertNil(model.note?.note)
        XCTAssertNotNil(model.note?.problem)
        await api.resume()
        await model.notesChanged()
        XCTAssertEqual(model.note?.title, "Paint colors")
        XCTAssertNil(model.note?.problem)
        XCTAssertEqual(model.unsavedCount, 0)
    }
    func testSigningOutForgetsEverythingAndSigningInStartsAgain() async throws {
        let model = AppModel(store: store)
        model.place = .notes
        model.search = "paint"
        model.startTask()
        model.newTask?.draft.title = "Half typed"
        await model.signOut()
        XCTAssertFalse(store.isConnected)
        XCTAssertEqual(store.tasks, [])
        XCTAssertEqual(model.unsavedCount, 0)
        XCTAssertEqual(model.search, "")
        XCTAssertEqual(model.place, .today)
        try await store.signIn { $0 } // sample data
        XCTAssertTrue(store.isConnected)
        XCTAssertFalse(store.tasks.isEmpty)
    }
    /// A session ends when signing out. A token made on a computer may be used elsewhere, so it is left alone, and each Navi has its own command for that.
    func testSigningOutSaysWhatIsLeft() throws {
        var hosted = try XCTUnwrap(Connection(address: Connection.hosted, token: "navi_" + String(repeating: "c", count: 43)))
        XCTAssertTrue(Connection.signOutMessage(hosted).contains("run pnpm navi:hosted token prod revoke mac on"), Connection.signOutMessage(hosted))
        let own = try XCTUnwrap(Connection(address: "https://mac.example.ts.net:8447/mcp", token: hosted.token))
        XCTAssertTrue(Connection.signOutMessage(own).contains("run pnpm navi:token revoke mac on"), Connection.signOutMessage(own))
        hosted.signedIn = true
        for connection in [hosted, nil] {
            let message = Connection.signOutMessage(connection)
            XCTAssertFalse(message.contains("pnpm"), message)
            XCTAssertTrue(message.contains("from this Mac"), message)
            XCTAssertFalse(message.contains("phone"), message)
        }
        XCTAssertTrue(SignIn.leftOpen.contains("revoke mac "))
    }
    /// What Apple checks when a build is uploaded.
    func testSaysWhatAppleAsks() throws {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool, false)
        let file = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        XCTAssertEqual(info["NSPrivacyTracking"] as? Bool, false)
        let collected = try XCTUnwrap(info["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        XCTAssertEqual(collected.map { $0["NSPrivacyCollectedDataType"] as? String }, ["NSPrivacyCollectedDataTypeOtherUserContent", "NSPrivacyCollectedDataTypeEmailAddress", "NSPrivacyCollectedDataTypeUserID"], "tasks and notes are kept on the hosted site, for the account that signed in")
        for kind in collected {
            XCTAssertEqual(kind["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
            XCTAssertEqual(kind["NSPrivacyCollectedDataTypeTracking"] as? Bool, false)
        }
        let used = try XCTUnwrap(info["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(used.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" }?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1"])
    }

    func testSampleDataNeverConnects() async {
        do { try await store.connect(Connection(address: "https://navi.test/mcp", token: "navi_" + String(repeating: "a", count: 43))!); XCTFail("should refuse") }
        catch { XCTAssertEqual(error.localizedDescription.contains("sample data"), true, "\(error)") }
    }

    // MARK: Look

    func testColoursMatchTheDesign() throws {
        let expected = ["Paper": ("f2f3ef", "100e16"), "Panel": ("ffffff", "1b1823"), "Line": ("dcddd7", "322d3d"), "Ink": ("1f1b27", "e9eae5"), "InkQuiet": ("5f5a69", "a7a2b3"), "Accent": ("1d6a69", "8fd3c8"), "Overdue": ("a62f4a", "f58a9d"), "Selected": ("dfecea", "1f3838")]
        for (name, (light, dark)) in expected {
            for (appearance, hex) in [(NSAppearance.Name.aqua, light), (.darkAqua, dark)] {
                let color = try XCTUnwrap(NSColor(named: name), name)
                var found = ""
                NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                    let c = color.usingColorSpace(.sRGB)!
                    found = [c.redComponent, c.greenComponent, c.blueComponent].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
                    XCTAssertEqual(c.alphaComponent, 1, name)
                }
                XCTAssertEqual(found, hex, "\(name) \(appearance.rawValue)")
            }
        }
    }
}

/// The sample data, with versions checked as the real server does, and a way to change things behind the app's back.
private actor Elsewhere: NaviAPI {
    private let demo = DemoAPI()
    private var lose = false
    private var held = false
    private var slowSearch: String?
    private var slowFails = false
    private var answered: [String: Data] = [:]

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
        let slow = tool == "find_notes" && slowSearch != nil && arguments["text"] == .string(slowSearch!)
        while held || (slow && slowSearch != nil) { try await Task.sleep(for: .milliseconds(5)) }
        if slow, slowFails { throw NaviError.unreachable }
        if tool == "update_tasks", case .array(let items)? = arguments["updates"], case .object(let item)? = items.first {
            let now = try await demo.openTasks().first { .string($0.id) == item["id"] }
            guard let now, item["expectedVersion"] == .int(now.version) else { throw NaviError.conflict }
        }
        if tool == "update_note" {
            let now = try JSONDecoder().decode(Note.self, from: await demo.call("get_note", ["id": arguments["id"]!]))
            guard arguments["expectedVersion"] == .int(now.version) else { throw NaviError.conflict }
        }
        if case .string(let id)? = arguments["requestId"], let answer = answered[id] { return answer }
        let answer = try await demo.call(tool, arguments)
        if case .string(let id)? = arguments["requestId"] { answered[id] = answer }
        if lose, tool.hasPrefix("create") { lose = false; throw NaviError.unreachable }
        return answer
    }
    func loseNextReply() { lose = true }
    /// Makes every reply wait until `release`.
    func hold() { held = true }
    func release() { held = false }
    func slow(search: String?, fails: Bool = false) { slowSearch = search; slowFails = fails }
    func changeTask(_ id: String, _ fields: [String: JSONValue]) async throws {
        _ = try await demo.call("update_tasks", ["updates": .array([.object(fields.merging(["id": .string(id)]) { $1 })])])
    }
    func changeNote(_ id: String, body: String) async throws { _ = try await demo.call("update_note", ["id": .string(id), "body": .string(body)]) }
}
