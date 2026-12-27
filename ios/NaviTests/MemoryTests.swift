import XCTest
@testable import Navi

final class MemoryTests: XCTestCase {
    private let token = "navi_" + String(repeating: "a", count: 43)

    private func api(_ address: String, _ reply: @escaping (URLRequest, [String: Any]) -> (Int, String)) -> LiveAPI {
        StubProtocol.reply = reply
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return LiveAPI(Connection(address: address, token: token)!, configuration: configuration)
    }

    // MARK: Client

    func testMemoryGoesToTheAppsOwnAddress() async throws {
        for address in ["https://navi.test/api/mcp", "https://navi.test/mcp"] {
            let token = token
            let found = try await api(address) { request, body in
                XCTAssertEqual(request.url?.absoluteString, "https://navi.test/api/app")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
                XCTAssertEqual(body["fn"] as? String, "memories")
                return (200, #"{"value":{"waiting":[{"id":"a","text":"Is vegetarian","quote":null,"from":"claude","mayChange":false,"checkAgain":false,"createdAt":"2026-03-10T09:00:00.000Z","confirmedAt":"2026-03-10T09:00:00.000Z","version":1,"replaces":null}],"kept":[],"forgotten":[]}}"#)
            }.memories()
            XCTAssertEqual(found.waiting.map(\.text), ["Is vegetarian"])
            XCTAssertTrue(found.waiting[0].source.contains("2026"), found.waiting[0].source)
        }
        let other = api("https://host.test:8447/mcp") { request, _ in
            XCTAssertEqual(request.url?.absoluteString, "https://host.test:8447/api/app")
            return (200, #"{"value":{"waiting":[],"kept":[],"forgotten":[]}}"#)
        }
        _ = try await other.memories()
    }

    func testMemoryErrorsAreReported() async {
        for (status, body, expected) in [(401, #"{"error":"no"}"#, NaviError.unauthorized), (502, "", .unreachable), (409, #"{"error":"Conflict: read it again"}"#, .conflict), (400, #"{"error":"Too long"}"#, .rejected("Too long")), (404, "<html>", .noMemory)] {
            do { _ = try await api("https://navi.test/mcp") { _, _ in (status, body) }.memories(); XCTFail("should fail") }
            catch { XCTAssertEqual(error as? NaviError, expected) }
        }
    }

    // MARK: Store

    @MainActor func testKeepForgetRestoreAndDelete() async throws {
        let store = Store(api: DemoAPI())
        await store.refresh()
        let first = try XCTUnwrap(store.memories?.waiting.first)
        try await store.keep(first)
        let kept = try XCTUnwrap(store.memories?.kept.first { $0.id == first.id })
        XCTAssertFalse(store.memories!.waiting.contains { $0.id == first.id })
        try await store.forget(kept)
        let forgotten = try XCTUnwrap(store.memories?.forgotten.first { $0.id == first.id })
        XCTAssertEqual(forgotten.wasKept, true)
        try await store.restore(forgotten)
        XCTAssertTrue(store.memories!.kept.contains { $0.id == first.id })
        try await store.forget(store.memories!.kept.first { $0.id == first.id }!)
        try await store.delete(store.memories!.forgotten.first { $0.id == first.id }!)
        XCTAssertFalse(store.memories!.forgotten.contains { $0.id == first.id })
        store.disconnect()
        XCTAssertNil(store.memories)
    }

    @MainActor func testAnOldAnswerDoesNotReplaceANewerList() async throws {
        let api = SlowMemories()
        let store = Store(api: api)
        await store.loadMemories()
        await api.holdNext()
        let slow = Task { await store.loadMemories() }
        while await !api.isHolding { try await Task.sleep(for: .milliseconds(5)) }
        try await store.keep(store.memories!.waiting[0])
        let now = store.memories
        await api.release()
        await slow.value
        XCTAssertEqual(store.memories, now)
    }

    // MARK: Editing

    @MainActor func testSavingASuggestionKeepsItToo() async throws {
        let store = Store(api: DemoAPI())
        await store.refresh()
        let edit = MemoryEdit(store.memories!.waiting[0], isWaiting: true)
        XCTAssertTrue(edit.canSave, "it can be kept as it is")
        edit.text = "Eats fish"
        let saved = await edit.save(to: store)
        XCTAssertTrue(saved)
        XCTAssertTrue(store.memories!.kept.contains { $0.text == "Eats fish" })
    }

    @MainActor func testAnEditDoesNotReplaceANewerVersionUnasked() async throws {
        let api = DemoAPI(), store = Store(api: api)
        await store.refresh()
        let old = store.memories!.kept[0]
        let edit = MemoryEdit(old, isWaiting: false)
        XCTAssertFalse(edit.canSave)
        edit.text = "Mine"
        _ = try await api.app("updateMemory", ["id": .string(old.id), "text": .string("Theirs")])

        let first = await edit.save(to: store)
        XCTAssertFalse(first)
        XCTAssertEqual(edit.theirs?.text, "Theirs")
        XCTAssertEqual(edit.text, "Mine")
        XCTAssertEqual(store.memories?.kept.first { $0.id == old.id }?.text, "Theirs")

        let second = await edit.replaceTheirs(in: store)
        XCTAssertTrue(second)
        XCTAssertEqual(store.memories?.kept.first { $0.id == old.id }?.text, "Mine")
    }

    @MainActor func testAnEditOfAForgottenMemorySaysSo() async throws {
        let store = Store(api: DemoAPI())
        await store.refresh()
        let old = store.memories!.kept[0]
        let edit = MemoryEdit(old, isWaiting: false)
        edit.text = "Mine"
        try await store.forget(old)
        let saved = await edit.save(to: store)
        XCTAssertFalse(saved)
        XCTAssertNil(edit.theirs)
        XCTAssertTrue(edit.problem?.contains("forgotten") == true, edit.problem ?? "nothing said")
        XCTAssertEqual(edit.text, "Mine")
    }

    // MARK: Apple Watch

    @MainActor func testTheWatchCanKeepOrDiscardButNothingElse() async throws {
        let store = Store(api: DemoAPI())
        var pushed: WatchSnapshot?
        store.onChange = { pushed = store.watchSnapshot }
        let first = await store.answer(.refresh)
        let waiting = try XCTUnwrap(first.snapshot.memories)
        XCTAssertEqual(waiting.map(\.id), store.memories?.waiting.map(\.id))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(first), as: UTF8.self).contains("Plays the cello"), "what is already kept stays on the phone")

        let kept = await store.answer(.keepMemory(id: waiting[0].id, version: waiting[0].version))
        XCTAssertNil(kept.problem)
        XCTAssertEqual(kept.snapshot.memories?.count, waiting.count - 1)
        XCTAssertEqual(pushed?.memories?.count, waiting.count - 1)
        XCTAssertTrue(store.memories!.kept.contains { $0.id == waiting[0].id })
        let discarded = await store.answer(.discardMemory(id: waiting[1].id, version: waiting[1].version))
        XCTAssertEqual(discarded.snapshot.memories, [])
        let again = await store.answer(.keepMemory(id: waiting[1].id, version: waiting[1].version))
        XCTAssertNotNil(again.problem)
    }

    func testManyLongSuggestionsStillFitInAMessage() throws {
        let many = (0..<30).map { Memory(id: "\($0)", text: String(repeating: "é", count: 300), from: "claude", createdAt: "", confirmedAt: "", replaces: .init(id: "x", text: String(repeating: "é", count: 300))) }
        let tasks = (0..<600).map { NaviTask(id: "\($0)", title: String(repeating: "é", count: 400), dueDate: "2026-03-10") }
        let sent = WatchSnapshot(tasks: tasks, isConnected: true, lastSync: nil, memories: many, now: Day.date("2026-03-10T12:00")!)
        XCTAssertGreaterThan(sent.memories!.count, 3)
        XCTAssertEqual(sent.memories!.count + (sent.memoriesLeftOut ?? 0), 30)
        XCTAssertLessThan(try JSONEncoder().encode(sent).count, 60_000)
    }
}

/// Holds one answer back, as a slow connection would.
private actor SlowMemories: NaviAPI {
    private let demo = DemoAPI()
    private var holdsNext = false
    private(set) var isHolding = false
    func holdNext() { holdsNext = true }
    func release() { isHolding = false }
    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data { try await demo.call(tool, arguments) }
    func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data {
        let answer = try await demo.app(name, arguments)
        if holdsNext { holdsNext = false; isHolding = true; while isHolding { try await Task.sleep(for: .milliseconds(5)) } }
        return answer
    }
}
