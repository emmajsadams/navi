import AppKit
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

    // MARK: Notes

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

    // MARK: Connecting

    func testReadsWhatTheTokenCommandPrints() {
        let token = "navi_" + String(repeating: "a", count: 43)
        let printed = "Token for mac. It is shown only once:\n\n  \(token)\n\nOn that device, for Claude Code:\n  claude mcp add --scope user --transport http navi https://mac.example.ts.net:8447/mcp --header \"Authorization: Bearer \(token)\"\n"
        XCTAssertEqual(AppModel.connection(in: printed), Connection(address: "https://mac.example.ts.net:8447/mcp", token: token))
        XCTAssertNil(AppModel.connection(in: "https://mac.example.ts.net:8447/mcp"))
        XCTAssertNil(AppModel.connection(in: printed.replacingOccurrences(of: "https:", with: "http:")))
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
    private var answered: [String: Data] = [:]

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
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
    func changeTask(_ id: String, _ fields: [String: JSONValue]) async throws {
        _ = try await demo.call("update_tasks", ["updates": .array([.object(fields.merging(["id": .string(id)]) { $1 })])])
    }
    func changeNote(_ id: String, body: String) async throws { _ = try await demo.call("update_note", ["id": .string(id), "body": .string(body)]) }
}
