import Foundation

struct Recurrence: Codable, Hashable, Sendable {
    var every: Int
    var unit: String

    var label: String {
        if unit == "weekday" { return "Every weekday" }
        if every == 1 { return ["day": "Daily", "week": "Weekly", "month": "Monthly"][unit] ?? "Repeats" }
        return "Every \(every) \(unit)s"
    }
    var json: JSONValue { .object(["every": .int(every), "unit": .string(unit)]) }
}

struct NaviTask: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var description: String = ""
    var status: String = "todo"
    var priority: Int = 4
    var dueDate: String?
    var remindAt: String?
    var recurrence: Recurrence?
    var project: String?
    var labels: [String] = []
    var parentId: String?
    var version: Int = 1

    var isDone: Bool { status == "done" }

    static func dueFirst(_ a: NaviTask, _ b: NaviTask) -> Bool {
        (a.dueDate ?? "9999", a.priority, a.title, a.id) < (b.dueDate ?? "9999", b.priority, b.title, b.id)
    }
    static func urgentFirst(_ a: NaviTask, _ b: NaviTask) -> Bool {
        (a.priority, a.dueDate ?? "9999", a.title, a.id) < (b.priority, b.dueDate ?? "9999", b.title, b.id)
    }
}

struct NoteSummary: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var folder: String?
    var preview: String?
    var updatedAt: String
    var version: Int
}

struct Note: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var folder: String?
    var body: String
    var version: Int
}

/// A short fact about the owner. Every AI reads the kept ones; a waiting one is only a suggestion.
struct Memory: Codable, Identifiable, Hashable, Sendable {
    struct Replaced: Codable, Hashable, Sendable { var id: String; var text: String }
    var id: String
    var text: String
    var quote: String?
    var from: String
    var mayChange = false
    /// It can change and hasn't been confirmed for six months.
    var checkAgain = false
    var createdAt: String
    var confirmedAt: String
    var version = 1
    /// The kept fact this suggestion takes the place of.
    var replaces: Replaced?
    /// For a forgotten one: false if it was a suggestion that was turned down.
    var wasKept: Bool?

    var source: String { "\(from == "you" ? "Added by you" : "From \(from)"), \(Self.day(createdAt))" }
    var lastConfirmed: String { "Last confirmed \(Self.day(confirmedAt))" }
    private static func day(_ stamp: String) -> String {
        (try? Date(stamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }
}
struct Memories: Codable, Equatable, Sendable { var waiting: [Memory] = []; var kept: [Memory] = []; var forgotten: [Memory] = [] }

struct TaskPage: Codable, Sendable { var tasks: [NaviTask]; var truncated: Bool }
struct Saved: Codable, Sendable { var id: String; var title: String; var version: Int }
struct NotePage: Codable, Sendable { var notes: [NoteSummary]; var total: Int }

/// What the edit form holds. `changes` sends only what the person changed, so it cannot overwrite an edit made elsewhere to another field.
struct TaskDraft: Equatable, Sendable {
    var title = ""
    var description = ""
    var priority = 4
    var dueDate: String?
    var remindAt: String?
    var recurrence: Recurrence?
    var project = ""

    init(project: String = "", dueDate: String? = nil) { self.project = project; self.dueDate = dueDate }
    init(_ task: NaviTask) {
        title = task.title; description = task.description; priority = task.priority; dueDate = task.dueDate
        remindAt = task.remindAt; recurrence = task.recurrence; project = task.project ?? ""
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var projectName: String? {
        let name = project.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Moves the reminder along with the due date, as the server does.
    mutating func setDue(_ day: String?) {
        if let day, let old = dueDate, let remind = remindAt { remindAt = Day.shift(remind, from: old, to: day) }
        dueDate = day
        if day == nil { recurrence = nil }
    }

    /// The task changed elsewhere while this form was open: keep what the person edited and take the rest from the newer version.
    func rebased(from old: NaviTask, onto new: NaviTask) -> TaskDraft {
        let before = TaskDraft(old)
        var out = TaskDraft(new)
        func keep<T: Equatable>(_ field: WritableKeyPath<TaskDraft, T>) { if self[keyPath: field] != before[keyPath: field] { out[keyPath: field] = self[keyPath: field] } }
        keep(\.title); keep(\.description); keep(\.priority); keep(\.dueDate); keep(\.remindAt); keep(\.recurrence); keep(\.project)
        if out.dueDate == nil { out.recurrence = nil }
        return out
    }

    func changes(from task: NaviTask) -> [String: JSONValue] {
        let old = TaskDraft(task)
        var out: [String: JSONValue] = [:]
        if trimmedTitle != old.title { out["title"] = .string(trimmedTitle) }
        if description != old.description { out["description"] = .string(description) }
        if priority != old.priority { out["priority"] = .int(priority) }
        if dueDate != old.dueDate { out["dueDate"] = .optional(dueDate) }
        // Sent with any date change too, so the server keeps exactly what the form showed.
        if remindAt != old.remindAt || (dueDate != old.dueDate && remindAt != nil) { out["remindAt"] = .optional(remindAt) }
        if recurrence != old.recurrence { out["recurrence"] = recurrence?.json ?? .null }
        if projectName != task.project { out["project"] = .optional(projectName) }
        return out
    }

    var creation: [String: JSONValue] {
        var out: [String: JSONValue] = ["title": .string(trimmedTitle), "priority": .int(priority)]
        if !description.isEmpty { out["description"] = .string(description) }
        if let dueDate { out["dueDate"] = .string(dueDate) }
        if let remindAt { out["remindAt"] = .string(remindAt) }
        if let recurrence { out["recurrence"] = recurrence.json }
        if let projectName { out["project"] = .string(projectName) }
        return out
    }
}
