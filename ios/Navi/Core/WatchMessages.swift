import Foundation

/// What the iPhone and Apple Watch apps send each other. The watch holds no access token, so the phone calls Navi for it
/// and the token never leaves the phone.

/// The tasks a watch needs, cut down to fit in one message.
struct WatchSnapshot: Codable, Equatable, Sendable {
    /// Apple allows about 65 KB for a message; this leaves room for the rest of it.
    static let limit = 40_000

    var isConnected: Bool
    var tasks: [NaviTask] = []
    /// Due or overdue tasks that did not fit.
    var leftOut = 0
    /// How many suggestions wait for a yes or no. Nil if the phone doesn't know, or is older than this.
    var memoriesWaiting: Int?
    /// The suggestions that fit. Only in an answer to the watch: see `withoutMemories`.
    var memories: [WatchMemory]?
    /// Why the phone couldn't load them.
    var memoriesProblem: String?
    /// When the phone last heard from Navi.
    var lastSync: Date?
    /// Tells a newer message from one that arrived late.
    var sentAt: Date

    init(tasks all: [NaviTask], isConnected: Bool, lastSync: Date?, memories waiting: [Memory]? = [], memoriesProblem: String? = nil, now: Date = Date(), limit: Int = Self.limit) {
        self.isConnected = isConnected; self.lastSync = lastSync; sentAt = now
        let today = Day.string(now), week = Day.add(7, to: today)
        func isDue(_ task: NaviTask) -> Bool { (task.dueDate ?? "9999") <= today }
        // Due tasks first, then reminders, then the coming week, so the watch is still right if it hears nothing for a few days.
        func rank(_ task: NaviTask) -> Int { isDue(task) ? 0 : task.remindAt != nil ? 1 : 2 }
        let wanted = all.filter { !$0.isDone && ($0.remindAt != nil || ($0.dueDate ?? "9999") <= week) }
            .sorted { (rank($0), $0.remindAt ?? "9999", $0.id) < (rank($1), $1.remindAt ?? "9999", $1.id) }
        let encoder = JSONEncoder()
        var room = limit
        for var task in wanted {
            task.description = ""; task.labels = []; task.title = String(task.title.prefix(200))
            let size = (try? encoder.encode(task).count) ?? limit
            if size <= room { room -= size + 1; tasks.append(task) } else if isDue(task) { leftOut += 1 }
        }
        self.memoriesProblem = memoriesProblem
        guard let waiting else { return }
        var sent: [WatchMemory] = [], space = 10_000 // on top of `limit`, and together still well under Apple's
        for memory in waiting.map(WatchMemory.init) {
            let size = (try? encoder.encode(memory).count) ?? space + 1
            guard size <= space else { break }
            space -= size + 1; sent.append(memory)
        }
        memories = sent; memoriesWaiting = waiting.count
    }

    /// For anything sent without being asked. The system keeps those messages on both devices, and memories shouldn't be stored there.
    var withoutMemories: WatchSnapshot { var copy = self; copy.memories = nil; return copy }
}

/// A suggested memory, cut down to what is needed to say yes or no.
struct WatchMemory: Codable, Equatable, Identifiable, Sendable {
    var id: String, text: String, from: String
    /// The kept fact it takes the place of.
    var replaces: String?
    var version: Int
    init(_ memory: Memory) { id = memory.id; text = memory.text; from = memory.from; replaces = memory.replaces?.text; version = memory.version }
}

/// Everything a watch can ask for. The phone does nothing else on its behalf.
enum WatchRequest: Codable, Equatable, Sendable {
    case refresh
    case complete(id: String, version: Int)
    /// The task as it was before completing it, and the version completing gave it.
    case undo(NaviTask, version: Int)
    /// `requestId` stays the same across retries, so trying again never creates a duplicate.
    case create(title: String, dueDate: String, requestId: String)
    case keepMemory(id: String, version: Int)
    case discardMemory(id: String, version: Int)

    /// Only Navi's own apps may do these.
    var memoryChange: (name: String, arguments: [String: JSONValue])? {
        switch self {
        case .keepMemory(let id, let version): ("keepMemory", ["id": .string(id), "expectedVersion": .int(version)])
        case .discardMemory(let id, let version): ("forgetMemory", ["id": .string(id), "forgotten": .bool(true), "expectedVersion": .int(version)])
        default: nil
        }
    }
}

struct WatchReply: Codable, Sendable {
    var snapshot: WatchSnapshot
    /// The changed task's new version, which undo needs. The task itself could be private and too big to send.
    var version: Int?
    var problem: String?
    /// The change may have been saved even though there was a problem.
    var isUnsure = false
}

enum WatchMessage {
    private static let key = "navi"
    static func encode(_ value: some Encodable) throws -> [String: Any] { [key: try JSONEncoder().encode(value)] }
    static func decode<T: Decodable>(_ type: T.Type, from message: [String: Any]) -> T? {
        (message[key] as? Data).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

extension NaviAPI {
    /// Makes the change a watch asked for and returns what changed.
    func perform(_ request: WatchRequest) async throws -> [NaviTask] {
        func update(_ id: String, _ version: Int, _ changes: [String: JSONValue]) async throws -> [NaviTask] {
            let item = changes.merging(["id": .string(id), "expectedVersion": .int(version)]) { $1 }
            return try await call("update_tasks", ["updates": .array([.object(item)])], as: [NaviTask].self)
        }
        if let change = request.memoryChange { _ = try await app(change.name, change.arguments); return [] }
        switch request {
        case .refresh, .keepMemory, .discardMemory: return []
        case .complete(let id, let version): return try await update(id, version, ["status": .string("done")])
        case .undo(let task, let version): return try await update(task.id, version, ["status": .string(task.status), "dueDate": .optional(task.dueDate), "remindAt": .optional(task.remindAt)])
        case .create(let title, let dueDate, let requestId):
            var draft = TaskDraft(dueDate: dueDate)
            draft.title = title
            return try await call("create_tasks", ["tasks": .array([.object(draft.creation)]), "requestId": .string(requestId)], as: [NaviTask].self)
        }
    }
}
