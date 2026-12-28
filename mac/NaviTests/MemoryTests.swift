import XCTest
@testable import Navi

@MainActor
final class MemoryTests: XCTestCase {
    private var store: Store!
    private var model: AppModel!
    override func setUp() async throws {
        store = Store(api: DemoAPI())
        await store.refresh()
        model = AppModel(store: store)
        model.place = .memory
    }

    func testAddingShowsTheNewMemory() async {
        model.startMemory()
        XCTAssertFalse(model.canSave)
        model.memoryEdit?.text = "Lives in Leeds"
        XCTAssertEqual(model.unsavedCount, 1, "quitting asks first")
        model.startTask()
        XCTAssertNil(model.newTask, "one sheet at a time")
        await model.save()
        XCTAssertNil(model.memoryEdit)
        XCTAssertEqual(model.memory?.text, "Lives in Leeds")
        XCTAssertEqual(model.unsavedCount, 0)
    }

    func testWhatIsKeptOrForgottenStaysOpen() async throws {
        model.select(memory: "m1")
        try await store.keep(try XCTUnwrap(model.memory))
        XCTAssertEqual(model.memory?.id, "m1")
        XCTAssertFalse(store.memories!.kept.contains { $0.id == "m4" }, "the fact it replaces is no longer used")
        try await store.forget(try XCTUnwrap(model.memory))
        XCTAssertEqual(model.memory?.wasKept, true)
        try await store.delete(try XCTUnwrap(model.memory))
        XCTAssertNil(model.memory)
    }

    func testAnEditThatClashesStaysOpen() async throws {
        model.startMemory(store.memories!.kept[0])
        let edit = try XCTUnwrap(model.memoryEdit)
        edit.text = "Mine"
        try await store.save(store.memories!.kept[0], text: "Theirs", mayChange: false)
        await model.save()
        XCTAssertTrue(model.memoryEdit === edit)
        XCTAssertEqual(edit.theirs?.text, "Theirs")
        await model.saveMemory(replacing: true)
        XCTAssertNil(model.memoryEdit)
        XCTAssertEqual(model.memory?.text, "Mine")
    }

    func testCommandsForTasksAndNotesLeaveMemoryAlone() async {
        model.select(task: "2")
        model.task?.draft.title = "Changed"
        model.place = .memory
        XCTAssertNil(model.openTask)
        XCTAssertFalse(model.canSave)
        await model.save()
        XCTAssertTrue(model.task!.isChanged)
        model.showUnsaved()
        XCTAssertEqual(model.place, .all)
    }

    func testSigningOutForgetsMemory() async {
        model.select(memory: "m3")
        model.startMemory()
        await model.signOut()
        XCTAssertNil(model.memoryEdit)
        XCTAssertNil(model.memory)
        XCTAssertNil(store.memories)
    }
}
