import WatchConnectivity
import XCTest
@testable import Navi

/// The phone's half of the Apple Watch app.
final class WatchAnswerTests: XCTestCase {
    @MainActor func testDoesWhatTheWatchAsks() async {
        let store = Store(api: DemoAPI())
        var changes = 0
        store.onChange = { changes += 1 }
        let first = await store.answer(.refresh)
        XCTAssertNil(first.problem)
        let invoice = first.snapshot.tasks.first { $0.id == "2" }!
        XCTAssertEqual(invoice.description, "", "only what the watch shows is sent")
        XCTAssertFalse(first.snapshot.tasks.contains { $0.id == "6" }, "no date and no reminder")

        let done = await store.answer(.complete(id: "2", version: invoice.version))
        XCTAssertFalse(done.snapshot.tasks.contains { $0.id == "2" })
        XCTAssertFalse(store.tasks.contains { $0.id == "2" }, "the phone's own list changes too")
        XCTAssertNil(store.undo, "the watch offers undo, not the phone")

        let back = await store.answer(.undo(invoice, version: done.version!))
        XCTAssertEqual(back.snapshot.tasks.first { $0.id == "2" }?.dueDate, invoice.dueDate)
        XCTAssertEqual(store.tasks.first { $0.id == "2" }?.description, "Use the new template.", "undo keeps what the watch never saw")

        let made = await store.answer(.create(title: "Buy stamps", dueDate: invoice.dueDate!, requestId: "r"))
        XCTAssertTrue(made.snapshot.tasks.contains { $0.title == "Buy stamps" })
        XCTAssertGreaterThanOrEqual(changes, 4)
    }

    @MainActor func testAnAnswerLeavesOutWhatTheWatchDoesNotShow() async throws {
        let store = Store(api: DemoAPI())
        await store.refresh()
        let invoice = store.tasks.first { $0.id == "2" }!
        XCTAssertFalse(invoice.description.isEmpty)
        let reply = await store.answer(.complete(id: "2", version: invoice.version))
        XCTAssertNil(reply.problem)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self).contains(invoice.description))
    }

    @MainActor func testAFailureAnswersWithTheProblemAndTheTasks() async {
        for (error, unsure) in [(NaviError.unreachable, true), (.conflict, false)] {
            let store = Store(api: FailingChanges(error: error))
            await store.refresh()
            let reply = await store.answer(.complete(id: "2", version: 1))
            XCTAssertNotNil(reply.problem)
            XCTAssertEqual(reply.isUnsure, unsure)
            XCTAssertTrue(reply.snapshot.tasks.contains { $0.id == "2" })
        }
    }

    /// As the system would deliver it, on a background thread. The app under test is not connected to a Navi.
    func testAMessageFromTheWatchGetsAnAnswer() async throws {
        func deliver(_ message: [String: Any]) async -> [String: Any] {
            await withCheckedContinuation { done in WatchLink.shared.session(.default, didReceiveMessage: message) { done.resume(returning: $0) } }
        }
        let reply = WatchMessage.decode(WatchReply.self, from: await deliver(try WatchMessage.encode(WatchRequest.refresh)))
        XCTAssertEqual(reply?.snapshot.isConnected, false)
        XCTAssertEqual(reply?.problem, NaviError.notConnected.localizedDescription)
        let unknown = await deliver(["navi": Data("{}".utf8)])
        XCTAssertTrue(unknown.isEmpty, "a request this version doesn't know is still answered")
    }

    @MainActor func testDisconnectingEmptiesTheWatch() async {
        let store = Store(api: DemoAPI())
        await store.refresh()
        var sent: WatchSnapshot?
        store.onChange = { sent = store.watchSnapshot }
        store.disconnect()
        XCTAssertEqual(sent?.isConnected, false)
        XCTAssertEqual(sent?.tasks, [])
        let reply = await store.answer(.refresh)
        XCTAssertNotNil(reply.problem)
    }
}

private struct FailingChanges: NaviAPI {
    let demo = DemoAPI(), error: NaviError
    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
        if tool == "update_tasks" { throw error }
        return try await demo.call(tool, arguments)
    }
}
