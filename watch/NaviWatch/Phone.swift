import Foundation
import WatchConnectivity

/// The iPhone app, which talks to Navi for the watch.
protocol Phone: Sendable { func ask(_ request: WatchRequest) async throws -> WatchReply }

struct PhoneProblem: LocalizedError, Equatable {
    var message: String
    /// The change may have been saved anyway.
    var isUnsure = false
    var errorDescription: String? { message }

    static let away = PhoneProblem(message: "Can't reach your iPhone. Keep it nearby, then try again.")
    static let noAnswer = PhoneProblem(message: "Your iPhone didn't answer. Open Navi on it, then try again.")
    static let silent = PhoneProblem(message: "Your iPhone didn't answer, so this may not have been saved. Try again.", isUnsure: true)
}

/// Passes on whichever comes first: the answer, an error or running out of time.
final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WatchReply, Error>?
    init(_ continuation: CheckedContinuation<WatchReply, Error>) { self.continuation = continuation }
    func finish(_ result: Result<WatchReply, PhoneProblem>) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result.mapError { $0 })
    }
}

final class PairedPhone: NSObject, Phone, WCSessionDelegate {
    static let shared = PairedPhone()

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func ask(_ request: WatchRequest) async throws -> WatchReply {
        let session = WCSession.default
        // Right after launch the connection takes a moment to come up.
        for _ in 0..<40 where session.activationState != .activated || !session.isReachable { try await Task.sleep(for: .milliseconds(100)) }
        guard session.activationState == .activated, session.isReachable else { throw PhoneProblem.away }
        let message = try WatchMessage.encode(request)
        let silent = request == .refresh ? PhoneProblem.noAnswer : .silent
        return try await withCheckedThrowingContinuation { continuation in
            let done = FirstAnswer(continuation)
            session.sendMessage(message) { answer in
                if let reply = WatchMessage.decode(WatchReply.self, from: answer) { done.finish(.success(reply)) }
                else { done.finish(.failure(PhoneProblem(message: "The Navi app on your iPhone is a different version. Update both."))) }
            } errorHandler: { error in
                done.finish(.failure((error as? WCError)?.code == .notReachable ? .away : silent))
            }
            // The phone gives up on Navi after 20 seconds. The system can keep a message waiting for minutes.
            Task { try? await Task.sleep(for: .seconds(30)); done.finish(.failure(silent)) }
        }
    }

    private func receive(_ message: [String: Any]) {
        guard let snapshot = WatchMessage.decode(WatchSnapshot.self, from: message) else { return }
        Task { @MainActor in WatchStore.shared.receive(snapshot) }
    }
    // WatchConnectivity calls these on a background thread.
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { receive(session.receivedApplicationContext) }
    func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in if WatchStore.shared.problem != nil { await WatchStore.shared.refresh() } }
    }
    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) { receive(info) }
}

/// Sample data, for tests and screenshots. Used only when launched with `-demo`. Adding `-offline` makes every change fail,
/// and `-reminder` adds a task whose reminder is due within two minutes.
struct DemoPhone: Phone {
    var api: NaviAPI = DemoAPI()
    private let reminder = CommandLine.arguments.contains("-reminder") ? Day.stamp(Date().addingTimeInterval(60)) : nil

    func ask(_ request: WatchRequest) async throws -> WatchReply {
        func snapshot() async throws -> WatchSnapshot { WatchSnapshot(tasks: try await api.openTasks(), isConnected: true, lastSync: Date(), memories: (try? await api.memories().waiting) ?? []) }
        do {
            if let reminder, try await !api.openTasks().contains(where: { $0.title == "Stretch" }) {
                let task: [String: JSONValue] = ["title": .string("Stretch"), "dueDate": .string(Day.string(Date())), "remindAt": .string(reminder)]
                _ = try await api.call("create_tasks", ["tasks": .array([.object(task)])])
            }
            let version = try await api.perform(request).first?.version
            return WatchReply(snapshot: try await snapshot(), version: version)
        } catch { return WatchReply(snapshot: try await snapshot(), problem: error.localizedDescription, isUnsure: error as? NaviError == .unreachable) }
    }
}
