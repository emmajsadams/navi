import Foundation

/// Made-up data kept in memory, for UI tests and screenshots. Used only when launched with `-demo`. Adding `-offline` makes every change fail; `-lose-connection` lets a note load once and then never again; `-lose-note` does the same as if it had been deleted; `-session-ended` ends the session once the tasks are here.
actor DemoAPI: NaviAPI {
    private var tasks: [NaviTask]
    private var notes: [Note]
    private var memories: Memories
    private var made = 0
    private var noteReads = 0
    private var ended = false
    private var refused = false

    init() {
        let today = Day.string(Date())
        func due(_ days: Int) -> String { Day.add(days, to: today) }
        tasks = [
            NaviTask(id: "1", title: "Water the ferns", dueDate: today, remindAt: today + "T23:58", recurrence: Recurrence(every: 1, unit: "week"), project: "Home"),
            NaviTask(id: "2", title: "Send the invoice", description: "Use the new template.", priority: 1, dueDate: today, project: "Studio"),
            NaviTask(id: "3", title: "Return library books", priority: 2, dueDate: due(-3), project: "Errands"),
            NaviTask(id: "4", title: "Pick paint samples", priority: 3, dueDate: due(2), project: "Home"),
            NaviTask(id: "5", title: "Book train tickets", priority: 2, dueDate: due(4), remindAt: due(3) + "T09:00", project: "Errands"),
            NaviTask(id: "6", title: "Learn three constellations"),
        ]
        notes = [
            Note(id: "n1", title: "Trip ideas", folder: "Travel", body: "# Coast weekend\n\nTake the **early** train.\n\n- Lighthouse walk\n- Tide pools\n  - Check tide times\n- [x] Ask about bikes\n- [ ] Book a room\n\n> Bring a warm coat.", version: 1),
            Note(id: "n2", title: "Paint colors", folder: "Home", body: "Sage for the kitchen, chalk white for the hall.", version: 1),
        ]
        func fact(_ id: String, _ text: String, quote: String? = nil, from: String = "claude", daysAgo: Double, mayChange: Bool = false, checkAgain: Bool = false, replaces: Memory.Replaced? = nil, wasKept: Bool? = nil) -> Memory {
            let at = Self.stamp(Date().addingTimeInterval(-daysAgo * 86_400))
            return Memory(id: id, text: text, quote: quote, from: from, mayChange: mayChange, checkAgain: checkAgain, createdAt: at, confirmedAt: at, replaces: replaces, wasKept: wasKept)
        }
        memories = Memories(
            waiting: [
                fact("m1", "Works at the harbour bakery", quote: "I started at the harbour bakery on Monday", daysAgo: 1, mayChange: true, replaces: .init(id: "m4", text: "Works at a bookshop")),
                fact("m2", "Is vegetarian but eats fish", quote: "vegetarian, though I do eat fish", from: "codex", daysAgo: 0),
            ],
            kept: [
                fact("m3", "Plays the cello", from: "you", daysAgo: 40),
                fact("m4", "Works at a bookshop", daysAgo: 220, mayChange: true, checkAgain: true),
                fact("m5", "Prefers short answers without preamble", from: "codex", daysAgo: 12),
            ],
            forgotten: [fact("m6", "Is learning Portuguese", daysAgo: 90, wasKept: true)])
    }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
        if CommandLine.arguments.contains("-session-ended") { defer { ended = true }; if ended { refused = true; throw NaviError.unauthorized } }
        if tool == "get_note" {
            defer { noteReads += 1 }
            if noteReads > 0, CommandLine.arguments.contains("-lose-connection") { throw NaviError.unreachable }
            if noteReads > 0, CommandLine.arguments.contains("-lose-note") { throw NaviError.rejected("This note was deleted.") }
        }
        if CommandLine.arguments.contains("-offline"), !tool.hasPrefix("find"), !tool.hasPrefix("get") { throw NaviError.unreachable }
        let encoder = JSONEncoder()
        switch tool {
        case "find_tasks": return try encoder.encode(TaskPage(tasks: tasks.filter { !$0.isDone }, truncated: false))
        case "create_tasks", "update_tasks":
            guard case .array(let items)? = arguments[tool == "create_tasks" ? "tasks" : "updates"] else { throw NaviError.rejected("Bad arguments") }
            return try encoder.encode(try items.map(change))
        case "trash_item":
            tasks.removeAll { arguments["id"] == .string($0.id) }
            return Data("{}".utf8)
        case "find_notes":
            var found = notes
            if case .string(let text)? = arguments["text"] { found = found.filter { "\($0.title) \($0.body)".localizedCaseInsensitiveContains(text) } }
            let stamp = Date().ISO8601Format()
            return try encoder.encode(NotePage(notes: found.map { NoteSummary(id: $0.id, title: $0.title, folder: $0.folder, preview: $0.body, updatedAt: stamp, version: $0.version) }, total: found.count))
        case "get_note":
            guard let note = notes.first(where: { arguments["id"] == .string($0.id) }) else { throw NaviError.rejected("Not found") }
            return try encoder.encode(note)
        case "create_note", "update_note":
            var i = notes.firstIndex { arguments["id"] == .string($0.id) }
            if i == nil { made += 1; notes.insert(Note(id: "new-note\(made)", title: "", body: "", version: 0), at: 0); i = 0 }
            if case .string(let title)? = arguments["title"] { notes[i!].title = title }
            if case .string(let body)? = arguments["body"] { notes[i!].body = body }
            notes[i!].version += 1
            return try encoder.encode(Saved(id: notes[i!].id, title: notes[i!].title, version: notes[i!].version))
        default: throw NaviError.rejected("Not in the demo")
        }
    }

    private static func stamp(_ date: Date) -> String { date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)) }

    /// Follows the same rules as convex/memories.ts.
    func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data {
        if refused { throw NaviError.unauthorized }
        if name == "memories" { return try JSONEncoder().encode(memories) }
        if CommandLine.arguments.contains("-offline") { throw NaviError.unreachable }
        let text: String? = if case .string(let s)? = arguments["text"] { Memory.oneLine(s) } else { nil }
        if let t = text, t.isEmpty || t.utf16.count > 300 { throw NaviError.rejected("Memory must be 1 to 300 characters") }
        if name == "addMemory" {
            let now = Self.stamp(Date())
            if let i = memories.waiting.firstIndex(where: { $0.text == text }) {
                var kept = memories.waiting.remove(at: i)
                kept.replaces = nil; kept.version += 1; kept.confirmedAt = now
                memories.kept.append(kept)
                return try JSONEncoder().encode(kept)
            }
            made += 1
            let new = Memory(id: "new-memory\(made)", text: text ?? "", from: "you", mayChange: arguments["mayChange"] == .bool(true), createdAt: now, confirmedAt: now)
            memories.kept.append(new)
            return try JSONEncoder().encode(new)
        }
        let lists: [WritableKeyPath<Memories, [Memory]>] = [\.waiting, \.kept, \.forgotten]
        guard let list = lists.first(where: { memories[keyPath: $0].contains { .string($0.id) == arguments["id"] } }),
              let i = memories[keyPath: list].firstIndex(where: { .string($0.id) == arguments["id"] }) else { throw NaviError.rejected("Not found: no memory with that id") }
        var memory = memories[keyPath: list][i]
        if case .int(let version)? = arguments["expectedVersion"], version != memory.version { throw NaviError.conflict }
        memory.version += 1
        func move(to other: WritableKeyPath<Memories, [Memory]>) {
            memories[keyPath: list].remove(at: i)
            memories[keyPath: other].append(memory)
        }
        switch name {
        case "keepMemory", "updateMemory":
            if list == \.forgotten { throw NaviError.rejected("This memory was forgotten. Restore it first") }
            memory.text = text ?? memory.text
            if case .bool(let value)? = arguments["mayChange"] { memory.mayChange = value }
            memory.confirmedAt = Self.stamp(Date()); memory.checkAgain = false
            guard name == "keepMemory" || arguments["keep"] == .bool(true), list == \.waiting else { memories[keyPath: list][i] = memory; break }
            if let old = memory.replaces, let at = memories.kept.firstIndex(where: { $0.id == old.id }) {
                var gone = memories.kept.remove(at: at)
                gone.wasKept = true; gone.version += 1
                memories.forgotten.append(gone)
            }
            memory.replaces = nil
            move(to: \.kept)
        case "forgetMemory":
            guard arguments["forgotten"] == .bool(list != \.forgotten) else { throw NaviError.rejected("This memory was already \(list == \.forgotten ? "forgotten" : "restored")") }
            let wasKept = memory.wasKept
            memory.wasKept = list == \.forgotten ? nil : list == \.kept
            move(to: list != \.forgotten ? \.forgotten : wasKept == true ? \.kept : \.waiting)
        case "deleteMemory": memories[keyPath: list].remove(at: i)
        default: throw NaviError.rejected("Not in the demo")
        }
        return try JSONEncoder().encode(memory)
    }

    private func change(_ item: JSONValue) throws -> NaviTask {
        guard case .object(let fields) = item else { throw NaviError.rejected("Bad arguments") }
        var i = tasks.firstIndex { fields["id"] == .string($0.id) }
        if i == nil { made += 1; tasks.append(NaviTask(id: "new\(made)", title: "")); i = tasks.count - 1 }
        var task = tasks[i!]
        let old = task
        for (key, value) in fields {
            let text: String? = if case .string(let s) = value { s } else { nil }
            switch key {
            case "title": task.title = text ?? ""
            case "description": task.description = text ?? ""
            case "status": task.status = text ?? "todo"
            case "dueDate": task.dueDate = text
            case "remindAt": task.remindAt = text
            case "project": task.project = text
            case "priority": if case .int(let n) = value { task.priority = n }
            case "recurrence":
                if case .object(let r) = value, case .int(let every)? = r["every"], case .string(let unit)? = r["unit"] { task.recurrence = Recurrence(every: every, unit: unit) } else { task.recurrence = nil }
            default: break
            }
        }
        if task.isDone, task.recurrence != nil, let due = task.dueDate { task.status = "todo"; task.dueDate = Day.add(7, to: due) }
        if fields["remindAt"] == nil, let remind = old.remindAt, let from = old.dueDate, let to = task.dueDate { task.remindAt = Day.shift(remind, from: from, to: to) }
        task.version += 1
        tasks[i!] = task
        return task
    }
}
