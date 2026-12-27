import Foundation
import Observation

/// A memory being added or edited, in the iPhone and Mac apps.
@MainActor @Observable
final class MemoryEdit: Identifiable {
    /// The version being edited, or nil for a new one.
    private(set) var memory: Memory?
    /// A suggestion. Saving keeps it.
    let isWaiting: Bool
    var text: String
    var mayChange: Bool
    private(set) var saving = false
    var problem: String?
    /// The version saved somewhere else while this one was being edited.
    var theirs: Memory?

    init(_ memory: Memory? = nil, isWaiting: Bool = false) {
        self.memory = memory; self.isWaiting = isWaiting
        text = memory?.text ?? ""; mayChange = memory?.mayChange ?? false
    }

    var isChanged: Bool { text != (memory?.text ?? "") || mayChange != (memory?.mayChange ?? false) }
    var canSave: Bool { !saving && theirs == nil && (isChanged || isWaiting) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// True if it was saved. Otherwise `problem` or `theirs` says why, and what was typed is still here.
    func save(to store: Store) async -> Bool {
        guard canSave else { return false }
        saving = true
        defer { saving = false }
        problem = nil
        return await store.attempt(report: { self.problem = $0 }) {
            guard let memory else { return try await store.addMemory(text, mayChange: mayChange) }
            do { try await store.save(memory, text: text, mayChange: mayChange) } catch NaviError.conflict {
                await store.loadMemories()
                guard store.memoriesProblem == nil, let now = store.memories else { throw NaviError.unreachable }
                guard let new = (now.waiting + now.kept).first(where: { $0.id == memory.id }) else {
                    let forgotten = now.forgotten.contains { $0.id == memory.id }
                    throw NaviError.rejected(forgotten ? "This memory was forgotten somewhere else, so your change can't be saved. Restore it under Forgotten first." : "This memory was deleted somewhere else, so your change can't be saved. Copy your text and add it as a new memory.")
                }
                theirs = new
                throw CancellationError()
            }
        }
    }
    func replaceTheirs(in store: Store) async -> Bool {
        if let theirs { memory = theirs; self.theirs = nil }
        return await save(to: store)
    }
}
